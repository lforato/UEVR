#include <format>
#include <string>
#include <cstdint>
#include <cstring>
#include <algorithm>
#include <vector>

#include <utility/String.hpp>

#include <datatypes/Vector.hpp>
#include <datatypes/StructObject.hpp>
#include <ScriptUtility.hpp>

namespace lua::utility {
sol::object call_function(sol::this_state s, uevr::API::UObject* self, uevr::API::UFunction* fn, sol::variadic_args args);

uevr::API::UScriptStruct* get_vector_struct() {
    static auto vector_struct = []() {
        const auto modern_class = uevr::API::get()->find_uobject<uevr::API::UScriptStruct>(L"ScriptStruct /Script/CoreUObject.Vector");
        const auto old_class = modern_class == nullptr ? uevr::API::get()->find_uobject<uevr::API::UScriptStruct>(L"ScriptStruct /Script/CoreUObject.Object.Vector") : nullptr;

        return modern_class != nullptr ? modern_class : old_class;
    }();

    return vector_struct;
}

uevr::API::UScriptStruct* get_rotator_struct() {
    static auto rotator_struct = []() {
        const auto modern_class = uevr::API::get()->find_uobject<uevr::API::UScriptStruct>(L"ScriptStruct /Script/CoreUObject.Rotator");
        const auto old_class = modern_class == nullptr ? uevr::API::get()->find_uobject<uevr::API::UScriptStruct>(L"ScriptStruct /Script/CoreUObject.Object.Rotator") : nullptr;

        return modern_class != nullptr ? modern_class : old_class;
    }();

    return rotator_struct;
}

// ---------------------------------------------------------------------------------------------
// FText support.
// FText is never constructed, copied or destroyed by hand here: every operation goes through the
// engine's own reflected UKismetTextLibrary functions via ProcessEvent:
//   Conv_StringToText(FString) -> FText   (FText::FromString, creates a new owned FText)
//   Conv_TextToString(FText)   -> FString (FText::ToString)
//   GetEmptyText()             -> FText   (used to RELEASE an FText we own: the generated thunk does
//                                          `*(FText*)Result = ...`, i.e. an FText assignment, which
//                                          drops our reference properly; what remains in the slot is a
//                                          reference to the engine's static empty text, which never dies)
// The only layout assumption is that the first pointer of an FText is its TextData object pointer
// (null means "no text data", which we refuse to hand to the engine).
// ---------------------------------------------------------------------------------------------
namespace {
struct TextLibrary {
    uevr::API::UObject* cdo{nullptr};
    uevr::API::UFunction* text_to_string{nullptr};
    uevr::API::UFunction* string_to_text{nullptr};
    uevr::API::UFunction* empty_text{nullptr};
    size_t ftext_size{0};
};

const TextLibrary* get_text_library() {
    static TextLibrary lib{};
    static bool resolved{false};

    if (resolved) {
        return &lib;
    }

    const auto c = uevr::API::get()->find_uobject<uevr::API::UClass>(L"Class /Script/Engine.KismetTextLibrary");

    if (c == nullptr) {
        return nullptr; // try again next time (engine might not be fully initialized yet)
    }

    lib.cdo = c->get_class_default_object();
    lib.text_to_string = c->find_function(L"Conv_TextToString");
    lib.string_to_text = c->find_function(L"Conv_StringToText");
    lib.empty_text = c->find_function(L"GetEmptyText");

    if (lib.cdo == nullptr || lib.text_to_string == nullptr || lib.string_to_text == nullptr || lib.empty_text == nullptr) {
        return nullptr;
    }

    // GetEmptyText's parameter block is exactly one FText (the return value).
    lib.ftext_size = (size_t)lib.empty_text->get_properties_size();

    if (lib.ftext_size < 0x10 || lib.ftext_size > 0x40) {
        return nullptr;
    }

    resolved = true;
    return &lib;
}

const TextLibrary& require_text_library() {
    const auto lib = get_text_library();

    if (lib == nullptr) {
        throw sol::error("FText support unavailable: KismetTextLibrary (Conv_TextToString/Conv_StringToText/GetEmptyText) not found");
    }

    return *lib;
}

std::vector<uint8_t> make_param_block(uevr::API::UFunction* fn) {
    const auto ps = (size_t)std::max<int32_t>(fn->get_properties_size(), 0);
    return std::vector<uint8_t>(((ps + 15) / 16) * 16 + 16, 0);
}

size_t param_offset(uevr::API::UFunction* fn, const wchar_t* name) {
    const auto prop = fn->find_property(name);

    if (prop == nullptr) {
        throw sol::error(std::format("FText support: parameter '{}' not found", ::utility::narrow(name)));
    }

    return (size_t)prop->get_offset();
}

bool ftext_has_data(const void* ftext) {
    return ftext != nullptr && *(void* const*)ftext != nullptr;
}
}

bool is_ftext_supported() {
    return get_text_library() != nullptr;
}

std::wstring ftext_to_wstring(const void* ftext) {
    if (!ftext_has_data(ftext)) {
        return L"";
    }

    const auto& lib = require_text_library();
    static const auto in_offset = param_offset(lib.text_to_string, L"InText");
    static const auto ret_offset = param_offset(lib.text_to_string, L"ReturnValue");

    auto params = make_param_block(lib.text_to_string);

    // Non-owning bitwise view of the caller's FText. The native thunk only reads/copies it
    // (balanced ref count), so we must NOT release it afterwards.
    memcpy(&params[in_offset], ftext, lib.ftext_size);
    lib.text_to_string->call(lib.cdo, params.data());
    memset(&params[in_offset], 0, lib.ftext_size);

    auto& fstr = *(uevr::API::TArray<wchar_t>*)&params[ret_offset];
    std::wstring result{};

    if (fstr.data != nullptr && fstr.count > 0) {
        size_t len = (size_t)fstr.count;

        if (fstr.data[len - 1] == L'\0') {
            --len;
        }

        result.assign(fstr.data, len);
    }

    fstr.~TArray(); // FString allocated by the engine with FMalloc; TArray dtor frees it via FMalloc
    return result;
}

void release_ftext(void* ftext) {
    if (!ftext_has_data(ftext)) {
        return;
    }

    const auto lib = get_text_library();

    if (lib == nullptr) {
        return; // cannot release safely; leak instead of crashing
    }

    static const auto ret_offset = param_offset(lib->empty_text, L"ReturnValue");
    auto params = make_param_block(lib->empty_text);

    // Move our owned FText into the return slot; the thunk assigns FText::GetEmpty() over it,
    // which releases our reference through the engine's own TSharedRef code.
    memcpy(&params[ret_offset], ftext, lib->ftext_size);
    memset(ftext, 0, lib->ftext_size);
    lib->empty_text->call(lib->cdo, params.data());
    // params now holds a reference to the static empty text; intentionally not released.
}

void assign_ftext(void* dest, const std::wstring& str) {
    const auto& lib = require_text_library();
    static const auto in_offset = param_offset(lib.string_to_text, L"InString");
    static const auto ret_offset = param_offset(lib.string_to_text, L"ReturnValue");

    auto params = make_param_block(lib.string_to_text);

    // Non-owning FString pointing at our buffer; the thunk copies it.
    std::vector<wchar_t> buffer(str.begin(), str.end());
    buffer.push_back(L'\0');

    auto& fstr = *(uevr::API::TArray<wchar_t>*)&params[in_offset];
    fstr.data = buffer.data();
    fstr.count = (int32_t)buffer.size();
    fstr.capacity = fstr.count;

    lib.string_to_text->call(lib.cdo, params.data());

    // Never let the TArray destructor free our std::vector buffer.
    fstr.data = nullptr;
    fstr.count = 0;
    fstr.capacity = 0;

    void* new_text = &params[ret_offset];

    if (!ftext_has_data(new_text)) {
        throw sol::error("Conv_StringToText returned an empty FText");
    }

    // Swap the new (owned) FText in, then release whatever the destination held before.
    std::vector<uint8_t> old(lib.ftext_size);
    memcpy(old.data(), dest, lib.ftext_size);
    memcpy(dest, new_text, lib.ftext_size); // ownership moves to dest
    release_ftext(old.data());
}

bool is_object_valid(uevr::API::UObject* obj) {
    if (obj == nullptr || !uevr::API::UObjectHook::exists(obj)) {
        return false;
    }

    // Only dereference after exists() confirmed the pointer is a live entry of GUObjectArray.
    // UObjectBase layout (stable since UE4.0): vtable, EObjectFlags ObjectFlags, ...
    constexpr uint32_t RF_BeginDestroyed = 0x00008000;
    constexpr uint32_t RF_FinishDestroyed = 0x00010000;
    const auto flags = *(uint32_t*)((uintptr_t)obj + sizeof(void*));

    return (flags & (RF_BeginDestroyed | RF_FinishDestroyed)) == 0;
}

bool is_ue5() {
    static auto cached_result = []() {
        const auto c = get_vector_struct();

        if (c == nullptr) {
            return false;
        }

        return c->get_struct_size() == sizeof(glm::dvec3);
    }();
    
    return cached_result;
}

sol::object prop_to_object(sol::this_state s, void* self, uevr::API::FProperty* desc, bool is_self_temporary) {
    const auto propc = desc->get_class();

    if (propc == nullptr) {
        return sol::make_object(s, sol::lua_nil);
    }

    const auto name_hash = ::utility::hash(propc->get_fname()->to_string());
    const auto offset = desc->get_offset();

    switch (name_hash) {
    case L"BoolProperty"_fnv:
    {
        const auto fbp = (uevr::API::FBoolProperty*)desc;
        return sol::make_object(s, fbp->get_value_from_object(self));
    }
    case L"FloatProperty"_fnv:
        return sol::make_object(s, *(float*)((uintptr_t)self + offset));
    case L"DoubleProperty"_fnv:
        return sol::make_object(s, *(double*)((uintptr_t)self + offset));
    case L"ByteProperty"_fnv:
        return sol::make_object(s, *(uint8_t*)((uintptr_t)self + offset));
    case L"Int8Property"_fnv:
        return sol::make_object(s, *(int8_t*)((uintptr_t)self + offset));
    case L"Int16Property"_fnv:
        return sol::make_object(s, *(int16_t*)((uintptr_t)self + offset));
    case L"UInt16Property"_fnv:
        return sol::make_object(s, *(uint16_t*)((uintptr_t)self + offset));
    case L"IntProperty"_fnv:
        return sol::make_object(s, *(int32_t*)((uintptr_t)self + offset));
    case L"UIntProperty"_fnv:
    case L"UInt32Property"_fnv:
        return sol::make_object(s, *(uint32_t*)((uintptr_t)self + offset));
    case L"UInt64Property"_fnv:
        return sol::make_object(s, *(uint64_t*)((uintptr_t)self + offset));
    case L"Int64Property"_fnv:
        return sol::make_object(s, *(int64_t*)((uintptr_t)self + offset));
    case L"EnumProperty"_fnv:
    {
        const auto ep = (uevr::API::FEnumProperty*)desc;
        const auto np = ep->get_underlying_prop();

        if (np == nullptr) {
            return sol::make_object(s, sol::lua_nil);
        }

        const auto np_c = np->get_class();

        if (np_c == nullptr) {
            return sol::make_object(s, sol::lua_nil);
        }

        const auto np_name_hash = ::utility::hash(np_c->get_fname()->to_string());

        switch (np_name_hash) {
        case L"FloatProperty"_fnv:
            return sol::make_object(s, *(float*)((uintptr_t)self + offset));
        case L"DoubleProperty"_fnv:
            return sol::make_object(s, *(double*)((uintptr_t)self + offset));
        case L"ByteProperty"_fnv:
            return sol::make_object(s, *(uint8_t*)((uintptr_t)self + offset));
        case L"Int8Property"_fnv:
            return sol::make_object(s, *(int8_t*)((uintptr_t)self + offset));
        case L"Int16Property"_fnv:
            return sol::make_object(s, *(int16_t*)((uintptr_t)self + offset));
        case L"UInt16Property"_fnv:
            return sol::make_object(s, *(uint16_t*)((uintptr_t)self + offset));
        case L"IntProperty"_fnv:
            return sol::make_object(s, *(int32_t*)((uintptr_t)self + offset));
        case L"UIntProperty"_fnv:
        case L"UInt32Property"_fnv:
            return sol::make_object(s, *(uint32_t*)((uintptr_t)self + offset));
        case L"UInt64Property"_fnv:
            return sol::make_object(s, *(uint64_t*)((uintptr_t)self + offset));
        case L"Int64Property"_fnv:
            return sol::make_object(s, *(int64_t*)((uintptr_t)self + offset));
        };

        return sol::make_object(s, sol::lua_nil);
    }
    case L"NameProperty"_fnv:
        return sol::make_object(s, *(uevr::API::FName*)((uintptr_t)self + offset));
    case L"StrProperty"_fnv:
    {
        using FString = uevr::API::TArray<wchar_t>;
        const auto& str = *(FString*)((uintptr_t)self + offset);
        if (str.data == nullptr || str.count == 0) {
            return sol::make_object(s, "");
        }
        return sol::make_object(s, std::wstring(str.data, str.count));
    }
    case L"TextProperty"_fnv:
        // FText is returned to Lua as a plain string (FText::ToString semantics).
        return sol::make_object(s, ftext_to_wstring((void*)((uintptr_t)self + offset)));
    case L"InterfaceProperty"_fnv:
    case L"ObjectProperty"_fnv:
        if (*(uevr::API::UObject**)((uintptr_t)self + offset) == nullptr) {
            return sol::make_object(s, sol::lua_nil);
        }

        return sol::make_object(s, *(uevr::API::UObject**)((uintptr_t)self + offset));
    case L"ClassProperty"_fnv:
        if (*(uevr::API::UClass**)((uintptr_t)self + offset) == nullptr) {
            return sol::make_object(s, sol::lua_nil);
        }

        return sol::make_object(s, *(uevr::API::UClass**)((uintptr_t)self + offset));
    case L"Function"_fnv:
        return sol::make_object(s, (uevr::API::UFunction*)desc); // Not actually a property inside the object
    case L"StructProperty"_fnv:
    {
        const auto struct_data = (void*)((uintptr_t)self + offset);
        const auto struct_desc = ((uevr::API::FStructProperty*)desc)->get_struct();

        if (struct_desc == nullptr) {
            return sol::make_object(s, sol::lua_nil);
        }

        if (struct_desc == get_vector_struct() || struct_desc == get_rotator_struct()) {
            if (is_ue5()) {
                if (is_self_temporary) {
                    return sol::make_object(s, *(lua::datatypes::Vector3d*)struct_data);
                } else {
                    return sol::make_object(s, (lua::datatypes::Vector3d*)struct_data);
                }
            }

            if (is_self_temporary) {
                return sol::make_object(s, *(lua::datatypes::Vector3f*)struct_data);
            } else {
                return sol::make_object(s, (lua::datatypes::Vector3f*)struct_data);
            }
        }

        if (is_self_temporary) {
            auto new_object = std::make_unique<lua::datatypes::StructObject>(struct_desc);
            memcpy(new_object->object, struct_data, new_object->created_object.size());
            return sol::make_object(s, std::move(new_object));
        }

        auto new_object = std::make_unique<lua::datatypes::StructObject>(struct_data, struct_desc);
        return sol::make_object(s, std::move(new_object));
    }
    case L"ArrayProperty"_fnv:
    {
        const auto inner_prop = ((uevr::API::FArrayProperty*)desc)->get_inner();

        if (inner_prop == nullptr) {
            return sol::make_object(s, sol::lua_nil);
        }

        const auto inner_c = inner_prop->get_class();

        if (inner_c == nullptr) {
            return sol::make_object(s, sol::lua_nil);
        }

        const auto inner_name_hash = ::utility::hash(inner_c->get_fname()->to_string());

        switch (inner_name_hash) {
        case L"InterfaceProperty"_fnv:
        case L"ObjectProperty"_fnv:
        {
            const auto& arr = *(uevr::API::TArray<uevr::API::UObject*>*)((uintptr_t)self + offset);

            if (arr.data == nullptr || arr.count == 0) {
                return sol::make_object(s, sol::lua_nil);
            }

            auto lua_arr = sol::state_view{s}.create_table();

            for (size_t i = 0; i < arr.count; ++i) {
                lua_arr[i + 1] = sol::make_object(s, arr.data[i]);
            }

            return sol::make_object(s, lua_arr);
        }
        case L"ClassProperty"_fnv:
        {
            const auto& arr = *(uevr::API::TArray<uevr::API::UClass*>*)((uintptr_t)self + offset);

            if (arr.data == nullptr || arr.count == 0) {
                return sol::make_object(s, sol::lua_nil);
            }

            auto lua_arr = sol::state_view{s}.create_table();

            for (size_t i = 0; i < arr.count; ++i) {
                lua_arr[i + 1] = sol::make_object(s, arr.data[i]);
            }

            return sol::make_object(s, lua_arr);
        }
        // TODO: Add support for other types
        };

        return sol::make_object(s, sol::lua_nil);
    }
    };

    return sol::make_object(s, sol::lua_nil);
}

sol::object prop_to_object(sol::this_state s, void* self, uevr::API::UStruct* c, const std::wstring& name) {
    const auto desc = c->find_property(name.c_str());

    if (desc == nullptr) {
        if (auto fn = c->find_function(name.c_str()); fn != nullptr) {
            /*return sol::make_object(s, [self, s, fn](sol::variadic_args args) {
                return call_function(s, self, fn, args);
            });*/
            return sol::make_object(s, fn);
        }

        return sol::make_object(s, sol::lua_nil);
    }

    return prop_to_object(s, self, desc);
}

sol::object prop_to_object(sol::this_state s, uevr::API::UObject* self, const std::wstring& name) {
    const auto c = self->get_class();

    if (c == nullptr) {
        return sol::make_object(s, sol::lua_nil);
    }

    return prop_to_object(s, self, c, name);
}

void set_property(sol::this_state s, void* self, uevr::API::UStruct* c, const std::wstring& name, sol::object value, std::vector<std::unique_ptr<wchar_t[]>>* dynamic_strings) {
    const auto desc = c->find_property(name.c_str());

    if (desc == nullptr) {
        throw sol::error(std::format("[set_property] Property '{}' not found", ::utility::narrow(name)));
    }

    set_property(s, self, c, desc, value, dynamic_strings);
}

void set_property(sol::this_state s, void* self, uevr::API::UStruct* owner_c, uevr::API::FProperty* desc, sol::object value, std::vector<std::unique_ptr<wchar_t[]>>* dynamic_strings) {
    const auto propc = desc->get_class();

    if (propc == nullptr) {
        throw sol::error(std::format("[set_property] Property '{}' has no class", ::utility::narrow(desc->get_fname()->to_string())));
    }

    const auto name_hash = ::utility::hash(propc->get_fname()->to_string());
    const auto offset = desc->get_offset();

    switch (name_hash) {
    case L"BoolProperty"_fnv:
    {
        const auto fbp = (uevr::API::FBoolProperty*)desc;
        fbp->set_value_in_object(self, value.as<bool>());
        return;
    }
    case L"FloatProperty"_fnv:
        *(float*)((uintptr_t)self + offset) = value.as<float>();
        return;
    case L"DoubleProperty"_fnv:
        *(double*)((uintptr_t)self + offset) = value.as<double>();
        return;
    case L"ByteProperty"_fnv:
        *(uint8_t*)((uintptr_t)self + offset) = value.as<uint8_t>();
        return;
    case L"Int8Property"_fnv:
        *(int8_t*)((uintptr_t)self + offset) = value.as<int8_t>();
        return;
    case L"Int16Property"_fnv:
        *(int16_t*)((uintptr_t)self + offset) = value.as<int16_t>();
        return;
    case L"UInt16Property"_fnv:
        *(uint16_t*)((uintptr_t)self + offset) = value.as<uint16_t>();
        return;
    case L"IntProperty"_fnv:
        *(int32_t*)((uintptr_t)self + offset) = value.as<int32_t>();
        return;
    case L"UIntProperty"_fnv:
    case L"UInt32Property"_fnv:
        *(uint32_t*)((uintptr_t)self + offset) = value.as<uint32_t>();
        return;
    case L"UInt64Property"_fnv:
        *(uint64_t*)((uintptr_t)self + offset) = value.as<uint64_t>();
        return;
    case L"Int64Property"_fnv:
        *(int64_t*)((uintptr_t)self + offset) = value.as<int64_t>();
        return;
    case L"EnumProperty"_fnv:
    {
        const auto ep = (uevr::API::FEnumProperty*)desc;
        const auto np = ep->get_underlying_prop();

        if (np == nullptr) {
            throw sol::error("Enum property has no underlying property");
        }

        const auto np_c = np->get_class();

        if (np_c == nullptr) {
            throw sol::error("Enum property's underlying property has no class");
        }

        const auto np_name_hash = ::utility::hash(np_c->get_fname()->to_string());

        switch (np_name_hash) {
        case L"FloatProperty"_fnv:
            *(float*)((uintptr_t)self + offset) = value.as<float>();
            return;
        case L"DoubleProperty"_fnv:
            *(double*)((uintptr_t)self + offset) = value.as<double>();
            return;
        case L"ByteProperty"_fnv:
            *(uint8_t*)((uintptr_t)self + offset) = value.as<uint8_t>();
            return;
        case L"Int8Property"_fnv:
            *(int8_t*)((uintptr_t)self + offset) = value.as<int8_t>();
            return;
        case L"Int16Property"_fnv:
            *(int16_t*)((uintptr_t)self + offset) = value.as<int16_t>();
            return;
        case L"UInt16Property"_fnv:
            *(uint16_t*)((uintptr_t)self + offset) = value.as<uint16_t>();
            return;
        case L"IntProperty"_fnv:
            *(int32_t*)((uintptr_t)self + offset) = value.as<int32_t>();
            return;
        case L"UIntProperty"_fnv:
        case L"UInt32Property"_fnv:
            *(uint32_t*)((uintptr_t)self + offset) = value.as<uint32_t>();
            return;
        case L"UInt64Property"_fnv:
            *(uint64_t*)((uintptr_t)self + offset) = value.as<uint64_t>();
            return;
        case L"Int64Property"_fnv:
            *(int64_t*)((uintptr_t)self + offset) = value.as<int64_t>();
            return;
        };

        throw sol::error("Could not set enum property");
    }
    case L"NameProperty"_fnv:
        if (value.is<std::string>()) {
            const auto arg = ::utility::widen(value.as<std::string>());
            *(uevr::API::FName*)((uintptr_t)self + offset) = uevr::API::FName{arg};
        } else if (value.is<std::wstring>()) {
            const auto arg = value.as<std::wstring>();
            *(uevr::API::FName*)((uintptr_t)self + offset) = uevr::API::FName{arg};
        } else if (value.is<uevr::API::FName>()) {
            const auto arg = value.as<uevr::API::FName>();
            *(uevr::API::FName*)((uintptr_t)self + offset) = arg;
        } else {
            throw sol::error("Invalid argument type for FName");
        }

        return;
    case L"InterfaceProperty"_fnv:
    case L"ObjectProperty"_fnv:
        *(uevr::API::UObject**)((uintptr_t)self + offset) = value.as<uevr::API::UObject*>();
        return;
    case L"ClassProperty"_fnv:
        *(uevr::API::UClass**)((uintptr_t)self + offset) = value.as<uevr::API::UClass*>();
        return;
    case L"ArrayProperty"_fnv:
        throw sol::error("Setting array properties is not supported (yet)");
    case L"StrProperty"_fnv:
    {
        const auto arg_obj = value;
        using FString = uevr::API::TArray<wchar_t>;

        auto& fstr = *(FString*)&*(uevr::API::TArray<wchar_t>*)((uintptr_t)self + offset);

        if (arg_obj.is<std::wstring>()) {
            const auto src = arg_obj.as<std::wstring>();

            // Dynamic strings is used for temporary stuff like function calls
            // when we set a property it can exist permanently
            if (dynamic_strings != nullptr) {
                auto buffer = std::make_unique<wchar_t[]>(src.size() + 1);
                std::copy(src.begin(), src.end(), buffer.get());
                buffer[src.size()] = L'\0';
    
                fstr.count = src.size() + 1;
                fstr.capacity = fstr.count;
                fstr.data = buffer.get();

                dynamic_strings->push_back(std::move(buffer));
            } else {
                // Use FMalloc (TODO)

            }
        } else if (arg_obj.is<std::string>()) {
            const auto src = ::utility::widen(arg_obj.as<std::string>());

            if (dynamic_strings != nullptr) {
                auto buffer = std::make_unique<wchar_t[]>(src.size() + 1);
                std::copy(src.begin(), src.end(), buffer.get());
                buffer[src.size()] = L'\0';

                fstr.count = src.size() + 1;
                fstr.capacity = fstr.count;
                fstr.data = buffer.get();

                dynamic_strings->push_back(std::move(buffer));
            } else {
                // Use FMalloc (TODO)
            }
        } else if (arg_obj.is<wchar_t*>()) {
            const auto src = std::wstring_view{arg_obj.as<wchar_t*>()};

            if (dynamic_strings != nullptr) {
                auto buffer = std::make_unique<wchar_t[]>(src.size() + 1);
                std::copy(src.begin(), src.end(), buffer.get());
                buffer[src.size()] = L'\0';

                fstr.count = src.size() + 1;
                fstr.capacity = fstr.count;
                fstr.data = buffer.get();

                dynamic_strings->push_back(std::move(buffer));
            } else {
                // Use FMalloc (TODO)
            }
        } else {
            throw sol::error("Invalid argument type for FString");
        }

        return;
    }
    case L"StructProperty"_fnv:
    {
        const auto struct_desc = ((uevr::API::FStructProperty*)desc)->get_struct();

        if (struct_desc == nullptr) {
            throw sol::error("Struct property has no struct");
        }

        if (value.is<sol::lua_table>()) {
            // Go through each key in the table and set each property in the struct to the value (if it exists)
            for (const auto& [key, val] : value.as<sol::table>()) {
                if (!key.is<std::wstring>()) {
                    throw sol::error("Invalid key type for struct property (expected string)");
                }
                
                const auto prop = struct_desc->find_property(key.as<std::wstring>().c_str());

                if (prop == nullptr) {
                    throw sol::error(std::format("Struct property '{}' not found in {}", ::utility::narrow(key.as<std::wstring>()), ::utility::narrow(struct_desc->get_fname()->to_string())));
                }

                set_property(s, (void*)((uintptr_t)self + offset), struct_desc, prop, val, dynamic_strings);
            }
        } else if (value.is<lua::datatypes::StructObject>()) {
            const auto arg = value.as<lua::datatypes::StructObject>();

            if (arg.desc != struct_desc) {
                if (arg.desc != nullptr) {
                    throw sol::error(std::format("Invalid struct type for struct property (expected {}, got {})", ::utility::narrow(struct_desc->get_fname()->to_string()), ::utility::narrow(arg.desc->get_fname()->to_string())));
                } else {
                    throw sol::error(std::format("Invalid struct type for struct property (expected {})", ::utility::narrow(struct_desc->get_fname()->to_string())));
                }
            }

            memcpy((void*)((uintptr_t)self + offset), arg.object, struct_desc->get_struct_size());
        } else if (struct_desc == get_vector_struct() || struct_desc == get_rotator_struct()) { // Same layout
            if (value.is<lua::datatypes::Vector3f>()) {
                const auto arg = value.as<lua::datatypes::Vector3f>();

                if (is_ue5()) {
                    *(lua::datatypes::Vector3d*)((uintptr_t)self + offset) = arg;
                } else {
                    *(lua::datatypes::Vector3f*)((uintptr_t)self + offset) = arg;
                }
            } else if (value.is<lua::datatypes::Vector3d>()) {
                const auto arg = value.as<lua::datatypes::Vector3d>();

                if (is_ue5()) {
                    *(lua::datatypes::Vector3d*)((uintptr_t)self + offset) = arg;
                } else {
                    *(lua::datatypes::Vector3f*)((uintptr_t)self + offset) = arg;
                }
            } else {
                throw sol::error("Invalid argument type for FVector");
            }
        } else {
            throw sol::error("Invalid argument type for struct property");
        }

        return;
    }
    case L"TextProperty"_fnv:
    {
        // Lua string -> FText::FromString (via Conv_StringToText). nil -> empty text (never a zeroed FText).
        // Any FText previously stored at the destination is released properly.
        std::wstring str{};

        if (value.is<sol::lua_nil_t>()) {
            str.clear();
        } else if (value.get_type() == sol::type::string) {
            str = value.as<std::wstring>();
        } else if (value.get_type() == sol::type::number) {
            str = ::utility::widen(std::format("{}", value.as<double>()));
        } else {
            throw sol::error("Invalid argument type for FText (expected string)");
        }

        assign_ftext((void*)((uintptr_t)self + offset), str);
        return;
    }
    default:
        // nil leaves the zero-initialized value in place, which is a valid empty value for
        // containers (Map/Set), delegates and soft/weak references. Anything else cannot be
        // marshalled: throw so call_function never runs a UFunction with a garbage parameter.
        if (value.is<sol::lua_nil_t>()) {
            return;
        }

        throw sol::error(std::format("[set_property] unsupported property type: {} (property '{}')",
            ::utility::narrow(propc->get_fname()->to_string()),
            ::utility::narrow(desc->get_fname()->to_string())));
    };
}

void set_property(sol::this_state s, uevr::API::UObject* self, const std::wstring& name, sol::object value, std::vector<std::unique_ptr<wchar_t[]>>* dynamic_strings) {
    const auto c = self->get_class();

    if (c == nullptr) {
        throw sol::error("[set_property] Object has no class");
    }

    set_property(s, self, c, name, value, dynamic_strings);
}

sol::object call_function(sol::this_state s, uevr::API::UObject* self, uevr::API::UFunction* fn, sol::variadic_args args) {
    const auto fn_args = fn->get_child_properties();

    if (fn_args == nullptr) {
        fn->call(self, nullptr);
        return sol::make_object(s, sol::lua_nil);
    }

    std::vector<uint8_t> params{};
    size_t args_index{0};

    const auto ps = fn->get_properties_size();
    const auto ma = fn->get_min_alignment();

    if (ma > 1) {
        params.resize(((ps + ma - 1) / ma) * ma);
    } else {
        params.resize(ps);
    }

    uevr::API::FProperty* return_prop{nullptr};
    bool ret_is_bool{false};
    bool ret_is_array{false};

    //std::vector<uint8_t> dynamic_data{};
    std::vector<std::unique_ptr<wchar_t[]>> dynamic_strings{};
    std::vector<std::vector<uevr::API::UObject*>> dynamic_object_arrays{};
    std::unordered_map<uevr::API::FProperty*, size_t> prop_to_arg_index{}; // For out parameters

    // Every top-level FText in the parameter block is owned by us (inputs we created with
    // assign_ftext, outputs/return values written by the callee). Release them all when we leave,
    // on success or on error, AFTER the results have been converted to Lua strings.
    struct TextParamReleaser {
        std::vector<uint8_t>& params;
        std::vector<size_t> offsets{};

        ~TextParamReleaser() {
            for (const auto offset : offsets) {
                try {
                    release_ftext(&params[offset]);
                } catch (...) {
                    // never throw from a destructor; worst case is a small leak
                }
            }
        }
    } text_releaser{params};

    for (auto arg_desc = fn_args; arg_desc != nullptr; arg_desc = arg_desc->get_next()) {
        const auto arg_c = arg_desc->get_class();

        if (arg_c == nullptr) {
            continue;
        }

        const auto arg_c_name = arg_c->get_fname()->to_string();

        if (!arg_c_name.contains(L"Property")) {
            continue;
        }

        const auto prop_desc = (uevr::API::FProperty*)arg_desc;

        if (!prop_desc->is_param()) {
            continue;
        }

        if (arg_c_name == L"TextProperty") {
            text_releaser.offsets.push_back((size_t)prop_desc->get_offset());
        }

        if (prop_desc->is_return_param()) {
            return_prop = prop_desc;

            if (arg_c_name == L"BoolProperty") {
                ret_is_bool = true;
            } else if (arg_c_name == L"ArrayProperty") {
                ret_is_array = true;
            }

            continue;
        } else if (prop_desc->is_out_param()) {
            prop_to_arg_index[prop_desc] = args_index;
        }

        const auto arg_hash = ::utility::hash(arg_c_name);
        const auto offset = prop_desc->get_offset();

        if (arg_hash == L"StrProperty"_fnv) {
            const auto arg_obj = args[args_index++];
            using FString = uevr::API::TArray<wchar_t>;

            auto& fstr = *(FString*)&params[offset];

            if (arg_obj.is<std::wstring>()) {
                const auto src = arg_obj.as<std::wstring>();
                auto buffer = std::make_unique<wchar_t[]>(src.size() + 1);
                std::copy(src.begin(), src.end(), buffer.get());
                buffer[src.size()] = L'\0';

                fstr.count = src.size() + 1;
                fstr.capacity = fstr.count;
                fstr.data = buffer.get();

                dynamic_strings.push_back(std::move(buffer));
            } else if (arg_obj.is<std::string>()) {
                const auto src = ::utility::widen(arg_obj.as<std::string>());
                auto buffer = std::make_unique<wchar_t[]>(src.size() + 1);
                std::copy(src.begin(), src.end(), buffer.get());
                buffer[src.size()] = L'\0';

                fstr.count = src.size() + 1;
                fstr.capacity = fstr.count;
                fstr.data = buffer.get();

                dynamic_strings.push_back(std::move(buffer));
            } else if (arg_obj.is<wchar_t*>()) {
                const auto src = std::wstring_view{arg_obj.as<wchar_t*>()};

                auto buffer = std::make_unique<wchar_t[]>(src.size() + 1);
                std::copy(src.begin(), src.end(), buffer.get());
                buffer[src.size()] = L'\0';

                fstr.count = src.size() + 1;
                fstr.capacity = fstr.count;
                fstr.data = buffer.get();

                dynamic_strings.push_back(std::move(buffer));
            } else {
                throw sol::error("Invalid argument type for FString");
            }
        } else if (arg_hash == L"ArrayProperty"_fnv) {
            const auto inner_prop = ((uevr::API::FArrayProperty*)prop_desc)->get_inner();

            if (inner_prop == nullptr) {
                continue;
            }

            const auto inner_c = inner_prop->get_class();

            if (inner_c == nullptr) {
                continue;
            }

            const auto inner_name_hash = ::utility::hash(inner_c->get_fname()->to_string());

            switch (inner_name_hash) {
            case L"InterfaceProperty"_fnv:
            case L"ObjectProperty"_fnv:
            case L"ClassProperty"_fnv:
            {
                const auto arg_obj = args[args_index++];
                
                if (arg_obj.is<sol::lua_table>()) {
                    const auto arg_table = arg_obj.as<sol::lua_table>();

                    auto& arr = *(uevr::API::TArray<uevr::API::UObject*>*)&params[offset];

                    //if (!prop_desc->is_out_param()) {
                        auto& dynamic_arr = dynamic_object_arrays.emplace_back();
                        dynamic_arr.resize(arg_table.size());

                        for (size_t i = 0; i < arg_table.size(); ++i) {
                            dynamic_arr[i] = arg_table[i + 1];
                        }

                        arr.count = dynamic_arr.size();
                        arr.capacity = dynamic_arr.size();
                        arr.data = dynamic_arr.data();
                    //} else {
                       //throw sol::error("Cannot set an out parameter with an array (yet)");
                    //}
                } else {
                    throw sol::error("Invalid argument type for ArrayProperty<ObjectProperty>");
                }
            }
            default:
                continue;
            }
        } else {
            // Might need to check if this causes issues
            if (prop_desc->is_out_param() && args[args_index].is<sol::lua_table>()) {
                args_index++;
                continue; // This means the caller wants to actually use this as an out parameter and not set it
            }

            set_property(s, params.data(), fn, prop_desc, args[args_index++], &dynamic_strings);
        }
    }

    fn->call(self, params.data());

    // Handle out parameters
    for (const auto& [prop, arg_index] : prop_to_arg_index) {
        const auto prop_c = prop->get_class();
        const auto prop_name_hash = ::utility::hash(prop_c->get_fname()->to_string());
        
        if (args[arg_index].is<lua::datatypes::StructObject>()) {
            if (prop_name_hash != L"StructProperty"_fnv) {
                throw sol::error("Invalid struct type for out parameter");
            }

            const auto structprop = (uevr::API::FStructProperty*)prop;

            auto& arg = args[arg_index].as<lua::datatypes::StructObject>();

            if (structprop->get_struct() != arg.desc) {
                if (arg.desc != nullptr) {
                    throw sol::error(std::format("Invalid struct type for out parameter (expected {}, got {})", ::utility::narrow(prop_c->get_fname()->to_string()), ::utility::narrow(arg.desc->get_fname()->to_string())));
                } else {
                    throw sol::error(std::format("Invalid struct type for out parameter (expected {})", ::utility::narrow(prop_c->get_fname()->to_string())));
                }
            }

            memcpy(arg.object, (void*)((uintptr_t)params.data() + prop->get_offset()), structprop->get_struct()->get_struct_size());
        } else if (args[arg_index].is<sol::lua_table>()) {
            auto tbl = args[arg_index].as<sol::lua_table>();
            const auto tbl_was_empty = tbl.empty();
            auto result = prop_to_object(s, params.data(), prop, true);

            if (prop_name_hash == L"ArrayProperty"_fnv) {
                auto& arr = *(uevr::API::TArray<uevr::API::UObject*>*)((uintptr_t)params.data() + prop->get_offset());

                if (!arr.empty() && tbl_was_empty) {
                    // Shallow copy the array into the table
                    auto result_tbl = result.as<sol::lua_table>();
                    for (const auto& [k, v] : result_tbl) {
                        tbl[k] = v;
                    }
                    
                    arr.~TArray(); // This should be safe, as this is not our array
                } else {
                    tbl["result"] = result;
                }
            } else {
                tbl["result"] = result;
            }
        } else if (args[args_index].is<sol::nil_t>()) {
            // Do nothing
        } else {
            throw sol::error(std::format("Invalid argument type for argument {} ({})", arg_index, ::utility::narrow(prop_c->get_fname()->to_string())));
        }
    }

    // Handle return value
    if (return_prop != nullptr) {
        if (ret_is_bool) {
            return sol::make_object(s, ((uevr::API::FBoolProperty*)return_prop)->get_value_from_object(params.data()));
        }

        auto result = prop_to_object(s, params.data(), return_prop, true);

        if (ret_is_array) {
            const auto inner_prop = ((uevr::API::FArrayProperty*)return_prop)->get_inner();

            if (inner_prop == nullptr) {
                return result;
            }

            const auto inner_c = inner_prop->get_class();

            if (inner_c == nullptr) {
                return result;
            }

            const auto inner_name_hash = ::utility::hash(inner_c->get_fname()->to_string());

            switch (inner_name_hash) {
            case L"InterfaceProperty"_fnv:
            case L"ObjectProperty"_fnv:
            {
                //printf("ArrayProperty<ObjectProperty> cleanup\n");
                auto& arr = *(uevr::API::TArray<uevr::API::UObject*>*)&params[return_prop->get_offset()];
                arr.~TArray();
                break;
            }
            default:
            {
                //printf("ArrayProperty cleanup\n");
                // This will not work correctly on non-trivial types, but... we'll deal with that later
                auto& arr = *(uevr::API::TArray<void*>*)&params[return_prop->get_offset()];
                arr.~TArray();
                break;
            }
            }
        }

        return result;
    }

    return sol::make_object(s, sol::lua_nil);
}

sol::object call_function(sol::this_state s, uevr::API::UObject* self, const std::wstring& name, sol::variadic_args args) {
    const auto c = self->get_class();

    if (c == nullptr) {
        return sol::make_object(s, sol::lua_nil);
    }

    const auto fn = c->find_function(name.c_str());

    if (fn == nullptr) {
        return sol::make_object(s, sol::lua_nil);
    }

    return call_function(s, self, fn, args);
}
}