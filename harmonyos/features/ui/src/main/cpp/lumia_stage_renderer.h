#ifndef LUMIA_STAGE_RENDERER_H
#define LUMIA_STAGE_RENDERER_H

#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <ace/xcomponent/native_interface_xcomponent.h>
#include <native_display_soloist/native_display_soloist.h>

#include <array>
#include <atomic>
#include <cstdint>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace lumia {

struct FluidStageParams {
    float scrimStrength = 0.22f;
    float bgSaturation = 1.00f;
    float bgContrast = 1.04f;
    float targetLyricsMode = 0.0f;
    float audioBass = 0.0f;
    float audioMid = 0.0f;
    float audioHi = 0.0f;
    std::array<float, 16> fallbackColors = {
        0.10f, 0.14f, 0.24f, 1.0f,
        0.16f, 0.20f, 0.34f, 1.0f,
        0.08f, 0.10f, 0.19f, 1.0f,
        0.18f, 0.14f, 0.28f, 1.0f
    };
};

struct PendingArtworkUpload {
    uint32_t width = 0;
    uint32_t height = 0;
    bool immediate = false;
    std::vector<uint8_t> rgba;
};

struct OffscreenTarget {
    GLuint fbo = 0;
    GLuint tex = 0;
    int width = 0;
    int height = 0;
};

class LumiaFluidStageRenderer {
public:
    explicit LumiaFluidStageRenderer(std::string id);
    ~LumiaFluidStageRenderer();

    void AttachWindow(void* window, uint64_t width, uint64_t height);
    void Resize(uint64_t width, uint64_t height);
    void DetachWindow();

    void UpdateConfig(float scrim, float saturation, float contrast, float lyricsMode);
    void UpdatePalette(const float* rgb12);
    void QueueArtworkUpload(uint32_t width, uint32_t height, const uint8_t* rgba, size_t byteLen, bool immediate);
    void SetAudioLevels(float bass, float mid, float hi);
    void SetExpectedFrameRate(int32_t minFps, int32_t maxFps, int32_t expectedFps);
    bool IsReady() const { return ready_.load(); }

private:
    static void OnVSyncFrame(long long timestamp, long long targetTimestamp, void* data);
    void RenderFrame(long long timestampNs);
    bool EnsureEglInitialized();
    void ReleaseGlAndEgl();
    bool BuildPrograms();
    void EnsureOffscreenTargets();
    void DestroyOffscreenTargets();
    void UploadPendingArtworkLocked();
    static GLuint CompileShader(GLenum type, const char* source);
    static GLuint LinkProgram(const char* vertSrc, const char* fragSrc);

    std::string id_;
    std::mutex mutex_;

    void* nativeWindow_ = nullptr;
    uint64_t surfaceWidth_ = 0;
    uint64_t surfaceHeight_ = 0;
    std::atomic<bool> surfaceDirty_{false};
    std::atomic<bool> shutdownRequested_{false};
    std::atomic<bool> ready_{false};

    OH_DisplaySoloist* soloist_ = nullptr;

    // EGL / GLES3 resources (owned exclusively by DisplaySoloist thread)
    EGLDisplay eglDisplay_ = EGL_NO_DISPLAY;
    EGLConfig eglConfig_ = nullptr;
    EGLContext eglContext_ = EGL_NO_CONTEXT;
    EGLSurface eglSurface_ = EGL_NO_SURFACE;

    GLuint vao_ = 0;
    GLuint progFluid_ = 0;
    GLuint progKawaseDown_ = 0;
    GLuint progKawaseUp_ = 0;
    GLuint progComposite_ = 0;

    GLuint srcArtTex_ = 0;
    GLuint dstArtTex_ = 0;
    bool hasArtwork_ = false;
    float transitionMix_ = 1.0f;

    OffscreenTarget targetFluid_{};
    OffscreenTarget targetDown1_{};
    OffscreenTarget targetDown2_{};
    OffscreenTarget targetUp1_{};

    FluidStageParams params_{};
    PendingArtworkUpload pendingArt_{};
    bool hasPendingArt_ = false;

    float animTimeSec_ = 0.0f;
    float currentLyricsMode_ = 0.0f;
    long long lastFrameNs_ = 0;
};

class StageRegistry {
public:
    static StageRegistry& Instance();
    LumiaFluidStageRenderer* GetOrCreate(const std::string& id);
    LumiaFluidStageRenderer* Find(const std::string& id);
    void Remove(const std::string& id);

private:
    std::mutex mutex_;
    std::unordered_map<std::string, LumiaFluidStageRenderer*> map_;
};

} // namespace lumia

#endif // LUMIA_STAGE_RENDERER_H
