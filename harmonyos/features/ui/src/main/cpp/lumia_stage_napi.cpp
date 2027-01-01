#include "lumia_stage_renderer.h"

#include <napi/native_api.h>
#include <cstring>
#include <string>

namespace {

std::string GetXComponentId(OH_NativeXComponent* component) {
    if (component == nullptr) {
        return "";
    }
    char idBuf[OH_XCOMPONENT_ID_LEN_MAX + 1] = {};
    uint64_t idLen = OH_XCOMPONENT_ID_LEN_MAX + 1;
    if (OH_NativeXComponent_GetXComponentId(component, idBuf, &idLen) != OH_NATIVEXCOMPONENT_RESULT_SUCCESS) {
        return "";
    }
    return std::string(idBuf);
}

void OnSurfaceCreatedCB(OH_NativeXComponent* component, void* window) {
    std::string id = GetXComponentId(component);
    if (id.empty()) {
        return;
    }
    uint64_t width = 0;
    uint64_t height = 0;
    OH_NativeXComponent_GetXComponentSize(component, window, &width, &height);
    auto* renderer = lumia::StageRegistry::Instance().GetOrCreate(id);
    if (renderer != nullptr) {
        renderer->AttachWindow(window, width, height);
    }
}

void OnSurfaceChangedCB(OH_NativeXComponent* component, void* window) {
    std::string id = GetXComponentId(component);
    if (id.empty()) {
        return;
    }
    uint64_t width = 0;
    uint64_t height = 0;
    OH_NativeXComponent_GetXComponentSize(component, window, &width, &height);
    auto* renderer = lumia::StageRegistry::Instance().Find(id);
    if (renderer != nullptr) {
        renderer->Resize(width, height);
    }
}

void OnSurfaceDestroyedCB(OH_NativeXComponent* component, void* /*window*/) {
    std::string id = GetXComponentId(component);
    if (!id.empty()) {
        lumia::StageRegistry::Instance().Remove(id);
    }
}

void DispatchTouchEventCB(OH_NativeXComponent* /*component*/, void* /*window*/) {
    // Touch handling is coordinated at the ArkUI overlay gesture layer for synced seek/scroll.
}

OH_NativeXComponent_Callback g_xcomponentCallback = {
    OnSurfaceCreatedCB,
    OnSurfaceChangedCB,
    OnSurfaceDestroyedCB,
    DispatchTouchEventCB
};

std::string ReadNapiString(napi_env env, napi_value val) {
    size_t len = 0;
    if (napi_get_value_string_utf8(env, val, nullptr, 0, &len) != napi_ok || len == 0) {
        return "";
    }
    std::string out(len, '\0');
    napi_get_value_string_utf8(env, val, out.data(), len + 1, &len);
    return out;
}

double ReadNapiDouble(napi_env env, napi_value val, double fallback = 0.0) {
    double out = fallback;
    napi_get_value_double(env, val, &out);
    return out;
}

napi_value UpdateStageConfig(napi_env env, napi_callback_info info) {
    size_t argc = 5;
    napi_value args[5] = {};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc >= 5) {
        std::string id = ReadNapiString(env, args[0]);
        auto* renderer = lumia::StageRegistry::Instance().GetOrCreate(id);
        if (renderer != nullptr) {
            renderer->UpdateConfig(
                static_cast<float>(ReadNapiDouble(env, args[1], 0.22)),
                static_cast<float>(ReadNapiDouble(env, args[2], 1.00)),
                static_cast<float>(ReadNapiDouble(env, args[3], 1.04)),
                static_cast<float>(ReadNapiDouble(env, args[4], 0.0))
            );
        }
    }
    return nullptr;
}

napi_value UpdateStagePalette(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc >= 2) {
        std::string id = ReadNapiString(env, args[0]);
        auto* renderer = lumia::StageRegistry::Instance().GetOrCreate(id);
        uint32_t arrLen = 0;
        if (renderer != nullptr && napi_get_array_length(env, args[1], &arrLen) == napi_ok && arrLen >= 12) {
            float rgb[12] = {};
            for (uint32_t i = 0; i < 12; ++i) {
                napi_value elem = nullptr;
                if (napi_get_element(env, args[1], i, &elem) == napi_ok) {
                    rgb[i] = static_cast<float>(ReadNapiDouble(env, elem, 0.1));
                }
            }
            renderer->UpdatePalette(rgb);
        }
    }
    return nullptr;
}

napi_value UpdateStageArtwork(napi_env env, napi_callback_info info) {
    size_t argc = 5;
    napi_value args[5] = {};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc >= 5) {
        std::string id = ReadNapiString(env, args[0]);
        uint32_t width = static_cast<uint32_t>(ReadNapiDouble(env, args[1], 0));
        uint32_t height = static_cast<uint32_t>(ReadNapiDouble(env, args[2], 0));
        void* data = nullptr;
        size_t byteLen = 0;
        bool immediate = false;
        napi_get_value_bool(env, args[4], &immediate);
        if (napi_get_arraybuffer_info(env, args[3], &data, &byteLen) == napi_ok && data != nullptr) {
            auto* renderer = lumia::StageRegistry::Instance().GetOrCreate(id);
            if (renderer != nullptr) {
                renderer->QueueArtworkUpload(width, height, static_cast<const uint8_t*>(data), byteLen, immediate);
            }
        }
    }
    return nullptr;
}

napi_value SetStageFrameRate(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4] = {};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc >= 4) {
        std::string id = ReadNapiString(env, args[0]);
        auto* renderer = lumia::StageRegistry::Instance().Find(id);
        if (renderer != nullptr) {
            renderer->SetExpectedFrameRate(
                static_cast<int32_t>(ReadNapiDouble(env, args[1], 30)),
                static_cast<int32_t>(ReadNapiDouble(env, args[2], 120)),
                static_cast<int32_t>(ReadNapiDouble(env, args[3], 60))
            );
        }
    }
    return nullptr;
}

napi_value SetStageAudioLevels(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4] = {};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc >= 4) {
        std::string id = ReadNapiString(env, args[0]);
        auto* renderer = lumia::StageRegistry::Instance().Find(id);
        if (renderer != nullptr) {
            renderer->SetAudioLevels(
                static_cast<float>(ReadNapiDouble(env, args[1], 0.0)),
                static_cast<float>(ReadNapiDouble(env, args[2], 0.0)),
                static_cast<float>(ReadNapiDouble(env, args[3], 0.0))
            );
        }
    }
    return nullptr;
}

napi_value IsNativeStageReady(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    bool ready = false;
    if (argc >= 1) {
        std::string id = ReadNapiString(env, args[0]);
        auto* renderer = lumia::StageRegistry::Instance().Find(id);
        ready = renderer != nullptr && renderer->IsReady();
    }
    napi_value ret = nullptr;
    napi_get_boolean(env, ready, &ret);
    return ret;
}

napi_value InitModule(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"updateStageConfig", nullptr, UpdateStageConfig, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"updateStagePalette", nullptr, UpdateStagePalette, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"updateStageArtwork", nullptr, UpdateStageArtwork, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setStageFrameRate", nullptr, SetStageFrameRate, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setStageAudioLevels", nullptr, SetStageAudioLevels, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"isNativeStageReady", nullptr, IsNativeStageReady, nullptr, nullptr, nullptr, napi_default, nullptr}
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);

    // Register OH_NativeXComponent callback when loaded by an XComponent surface
    napi_value exportInstance = nullptr;
    if (napi_get_named_property(env, exports, OH_NATIVE_XCOMPONENT_OBJ, &exportInstance) == napi_ok &&
        exportInstance != nullptr) {
        OH_NativeXComponent* xcomp = nullptr;
        if (napi_unwrap(env, exportInstance, reinterpret_cast<void**>(&xcomp)) == napi_ok && xcomp != nullptr) {
            OH_NativeXComponent_RegisterCallback(xcomp, &g_xcomponentCallback);
        }
    }
    return exports;
}

napi_module g_lumiaStageModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = InitModule,
    .nm_modname = "lumia_stage",
    .nm_priv = nullptr,
    .reserved = {nullptr}
};

} // namespace

extern "C" __attribute__((constructor)) void RegisterLumiaStageModule(void) {
    napi_module_register(&g_lumiaStageModule);
}
