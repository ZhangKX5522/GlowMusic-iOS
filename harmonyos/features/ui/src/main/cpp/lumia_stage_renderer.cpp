#include "lumia_stage_renderer.h"
#include "lumia_fluid_shaders.h"

#include <hilog/log.h>
#include <algorithm>
#include <cstring>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x0045
#define LOG_TAG "LumiaStageGL"

namespace lumia {

StageRegistry& StageRegistry::Instance() {
    static StageRegistry inst;
    return inst;
}

LumiaFluidStageRenderer* StageRegistry::GetOrCreate(const std::string& id) {
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = map_.find(id);
    if (it != map_.end()) {
        return it->second;
    }
    auto* renderer = new LumiaFluidStageRenderer(id);
    map_[id] = renderer;
    return renderer;
}

LumiaFluidStageRenderer* StageRegistry::Find(const std::string& id) {
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = map_.find(id);
    return it != map_.end() ? it->second : nullptr;
}

void StageRegistry::Remove(const std::string& id) {
    LumiaFluidStageRenderer* victim = nullptr;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        auto it = map_.find(id);
        if (it != map_.end()) {
            victim = it->second;
            map_.erase(it);
        }
    }
    delete victim;
}

LumiaFluidStageRenderer::LumiaFluidStageRenderer(std::string id)
    : id_(std::move(id)) {}

LumiaFluidStageRenderer::~LumiaFluidStageRenderer() {
    DetachWindow();
}

void LumiaFluidStageRenderer::AttachWindow(void* window, uint64_t width, uint64_t height) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        nativeWindow_ = window;
        surfaceWidth_ = width;
        surfaceHeight_ = height;
        shutdownRequested_.store(false);
        surfaceDirty_.store(true);
    }

    if (soloist_ == nullptr) {
        soloist_ = OH_DisplaySoloist_Create(true);
        if (soloist_ != nullptr) {
            DisplaySoloist_ExpectedRateRange range{30, 120, 60};
            OH_DisplaySoloist_SetExpectedFrameRateRange(soloist_, &range);
            OH_DisplaySoloist_Start(soloist_, &LumiaFluidStageRenderer::OnVSyncFrame, this);
        }
    }
}

void LumiaFluidStageRenderer::Resize(uint64_t width, uint64_t height) {
    std::lock_guard<std::mutex> lock(mutex_);
    surfaceWidth_ = width;
    surfaceHeight_ = height;
    surfaceDirty_.store(true);
}

void LumiaFluidStageRenderer::DetachWindow() {
    shutdownRequested_.store(true);
    OH_DisplaySoloist* soloistToDestroy = nullptr;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        soloistToDestroy = soloist_;
        soloist_ = nullptr;
        nativeWindow_ = nullptr;
    }
    if (soloistToDestroy != nullptr) {
        OH_DisplaySoloist_Stop(soloistToDestroy);
        OH_DisplaySoloist_Destroy(soloistToDestroy);
    }
    ReleaseGlAndEgl();
}

void LumiaFluidStageRenderer::UpdateConfig(float scrim, float saturation, float contrast, float lyricsMode) {
    std::lock_guard<std::mutex> lock(mutex_);
    params_.scrimStrength = std::clamp(scrim, 0.0f, 0.85f);
    params_.bgSaturation = std::clamp(saturation, 0.15f, 1.80f);
    params_.bgContrast = std::clamp(contrast, 0.50f, 1.55f);
    params_.targetLyricsMode = std::clamp(lyricsMode, 0.0f, 1.0f);
}

void LumiaFluidStageRenderer::UpdatePalette(const float* rgb12) {
    if (rgb12 == nullptr) {
        return;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    for (int i = 0; i < 4; ++i) {
        params_.fallbackColors[i * 4 + 0] = std::clamp(rgb12[i * 3 + 0], 0.0f, 1.0f);
        params_.fallbackColors[i * 4 + 1] = std::clamp(rgb12[i * 3 + 1], 0.0f, 1.0f);
        params_.fallbackColors[i * 4 + 2] = std::clamp(rgb12[i * 3 + 2], 0.0f, 1.0f);
        params_.fallbackColors[i * 4 + 3] = 1.0f;
    }
}

void LumiaFluidStageRenderer::QueueArtworkUpload(
    uint32_t width,
    uint32_t height,
    const uint8_t* rgba,
    size_t byteLen,
    bool immediate
) {
    if (width == 0 || height == 0 || rgba == nullptr || byteLen < static_cast<size_t>(width) * height * 4) {
        return;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    pendingArt_.width = width;
    pendingArt_.height = height;
    pendingArt_.immediate = immediate;
    pendingArt_.rgba.assign(rgba, rgba + static_cast<size_t>(width) * height * 4);
    hasPendingArt_ = true;
}

void LumiaFluidStageRenderer::SetAudioLevels(float bass, float mid, float hi) {
    std::lock_guard<std::mutex> lock(mutex_);
    params_.audioBass = std::clamp(bass, 0.0f, 1.0f);
    params_.audioMid = std::clamp(mid, 0.0f, 1.0f);
    params_.audioHi = std::clamp(hi, 0.0f, 1.0f);
}

void LumiaFluidStageRenderer::SetExpectedFrameRate(int32_t minFps, int32_t maxFps, int32_t expectedFps) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (soloist_ == nullptr) {
        return;
    }
    int32_t safeMin = std::clamp(minFps, 1, 120);
    int32_t safeMax = std::clamp(maxFps, safeMin, 120);
    int32_t safeExp = std::clamp(expectedFps, safeMin, safeMax);
    DisplaySoloist_ExpectedRateRange range{safeMin, safeMax, safeExp};
    OH_DisplaySoloist_SetExpectedFrameRateRange(soloist_, &range);
}

void LumiaFluidStageRenderer::OnVSyncFrame(long long timestamp, long long /*targetTimestamp*/, void* data) {
    auto* self = static_cast<LumiaFluidStageRenderer*>(data);
    if (self != nullptr) {
        self->RenderFrame(timestamp);
    }
}

GLuint LumiaFluidStageRenderer::CompileShader(GLenum type, const char* source) {
    GLuint shader = glCreateShader(type);
    if (shader == 0) {
        return 0;
    }
    glShaderSource(shader, 1, &source, nullptr);
    glCompileShader(shader);
    GLint compiled = 0;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &compiled);
    if (!compiled) {
        char infoLog[512] = {};
        glGetShaderInfoLog(shader, sizeof(infoLog), nullptr, infoLog);
        OH_LOG_ERROR(LOG_APP, "Shader compile failed: %{public}s", infoLog);
        glDeleteShader(shader);
        return 0;
    }
    return shader;
}

GLuint LumiaFluidStageRenderer::LinkProgram(const char* vertSrc, const char* fragSrc) {
    GLuint vs = CompileShader(GL_VERTEX_SHADER, vertSrc);
    GLuint fs = CompileShader(GL_FRAGMENT_SHADER, fragSrc);
    if (vs == 0 || fs == 0) {
        if (vs != 0) glDeleteShader(vs);
        if (fs != 0) glDeleteShader(fs);
        return 0;
    }
    GLuint prog = glCreateProgram();
    glAttachShader(prog, vs);
    glAttachShader(prog, fs);
    glLinkProgram(prog);
    glDeleteShader(vs);
    glDeleteShader(fs);
    GLint linked = 0;
    glGetProgramiv(prog, GL_LINK_STATUS, &linked);
    if (!linked) {
        char infoLog[512] = {};
        glGetProgramInfoLog(prog, sizeof(infoLog), nullptr, infoLog);
        OH_LOG_ERROR(LOG_APP, "Program link failed: %{public}s", infoLog);
        glDeleteProgram(prog);
        return 0;
    }
    return prog;
}

bool LumiaFluidStageRenderer::BuildPrograms() {
    progFluid_ = LinkProgram(shaders::kFullscreenVert, shaders::kFluidFrag);
    progKawaseDown_ = LinkProgram(shaders::kFullscreenVert, shaders::kKawaseDownFrag);
    progKawaseUp_ = LinkProgram(shaders::kFullscreenVert, shaders::kKawaseUpFrag);
    progComposite_ = LinkProgram(shaders::kFullscreenVert, shaders::kFluidCompositeFrag);
    if (progFluid_ == 0 || progKawaseDown_ == 0 || progKawaseUp_ == 0 || progComposite_ == 0) {
        return false;
    }
    glGenVertexArrays(1, &vao_);
    auto createArtTex = []() -> GLuint {
        GLuint tex = 0;
        glGenTextures(1, &tex);
        glBindTexture(GL_TEXTURE_2D, tex);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        uint8_t px[4] = {20, 24, 38, 255};
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, px);
        return tex;
    };
    srcArtTex_ = createArtTex();
    dstArtTex_ = createArtTex();
    return true;
}

static void CreateTarget(OffscreenTarget& t, int w, int h) {
    if (t.fbo != 0 && t.width == w && t.height == h) {
        return;
    }
    if (t.fbo != 0) {
        glDeleteFramebuffers(1, &t.fbo);
        t.fbo = 0;
    }
    if (t.tex != 0) {
        glDeleteTextures(1, &t.tex);
        t.tex = 0;
    }
    t.width = std::max(8, w);
    t.height = std::max(8, h);
    glGenTextures(1, &t.tex);
    glBindTexture(GL_TEXTURE_2D, t.tex);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, t.width, t.height, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);

    glGenFramebuffers(1, &t.fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, t.fbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, t.tex, 0);
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
}

void LumiaFluidStageRenderer::EnsureOffscreenTargets() {
    // Low-res offscreen targets (fluid 192px wide -> Kawase 96 -> 48 -> 96) give buttery 120Hz silky clouds at minimal GPU cost
    int baseW = 192;
    int baseH = surfaceHeight_ > 0 && surfaceWidth_ > 0
        ? std::clamp(static_cast<int>(192.0 * static_cast<double>(surfaceHeight_) / static_cast<double>(surfaceWidth_)), 108, 384)
        : 340;
    CreateTarget(targetFluid_, baseW, baseH);
    CreateTarget(targetDown1_, baseW / 2, baseH / 2);
    CreateTarget(targetDown2_, baseW / 4, baseH / 4);
    CreateTarget(targetUp1_, baseW / 2, baseH / 2);
}

void LumiaFluidStageRenderer::DestroyOffscreenTargets() {
    OffscreenTarget* all[4] = {&targetFluid_, &targetDown1_, &targetDown2_, &targetUp1_};
    for (auto* t : all) {
        if (t->fbo != 0) { glDeleteFramebuffers(1, &t->fbo); t->fbo = 0; }
        if (t->tex != 0) { glDeleteTextures(1, &t->tex); t->tex = 0; }
        t->width = 0;
        t->height = 0;
    }
}

bool LumiaFluidStageRenderer::EnsureEglInitialized() {
    if (eglContext_ != EGL_NO_CONTEXT && eglSurface_ != EGL_NO_SURFACE) {
        return true;
    }
    void* win = nullptr;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        win = nativeWindow_;
    }
    if (win == nullptr) {
        return false;
    }

    eglDisplay_ = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (eglDisplay_ == EGL_NO_DISPLAY) {
        return false;
    }
    EGLint major = 0, minor = 0;
    if (!eglInitialize(eglDisplay_, &major, &minor)) {
        return false;
    }
    const EGLint configAttribs[] = {
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
        EGL_RED_SIZE, 8,
        EGL_GREEN_SIZE, 8,
        EGL_BLUE_SIZE, 8,
        EGL_ALPHA_SIZE, 8,
        EGL_NONE
    };
    EGLint numConfigs = 0;
    if (!eglChooseConfig(eglDisplay_, configAttribs, &eglConfig_, 1, &numConfigs) || numConfigs < 1) {
        return false;
    }
    const EGLint ctxAttribs[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
    eglContext_ = eglCreateContext(eglDisplay_, eglConfig_, EGL_NO_CONTEXT, ctxAttribs);
    if (eglContext_ == EGL_NO_CONTEXT) {
        return false;
    }
    eglSurface_ = eglCreateWindowSurface(eglDisplay_, eglConfig_, reinterpret_cast<EGLNativeWindowType>(win), nullptr);
    if (eglSurface_ == EGL_NO_SURFACE) {
        ReleaseGlAndEgl();
        return false;
    }
    if (!eglMakeCurrent(eglDisplay_, eglSurface_, eglSurface_, eglContext_)) {
        ReleaseGlAndEgl();
        return false;
    }
    eglSwapInterval(eglDisplay_, 0);
    if (!BuildPrograms()) {
        ReleaseGlAndEgl();
        return false;
    }
    EnsureOffscreenTargets();
    ready_.store(true);
    return true;
}

void LumiaFluidStageRenderer::ReleaseGlAndEgl() {
    ready_.store(false);
    if (eglDisplay_ != EGL_NO_DISPLAY) {
        if (eglContext_ != EGL_NO_CONTEXT && eglSurface_ != EGL_NO_SURFACE) {
            if (eglMakeCurrent(eglDisplay_, eglSurface_, eglSurface_, eglContext_)) {
                DestroyOffscreenTargets();
                if (srcArtTex_ != 0) { glDeleteTextures(1, &srcArtTex_); srcArtTex_ = 0; }
                if (dstArtTex_ != 0) { glDeleteTextures(1, &dstArtTex_); dstArtTex_ = 0; }
                if (progFluid_ != 0) { glDeleteProgram(progFluid_); progFluid_ = 0; }
                if (progKawaseDown_ != 0) { glDeleteProgram(progKawaseDown_); progKawaseDown_ = 0; }
                if (progKawaseUp_ != 0) { glDeleteProgram(progKawaseUp_); progKawaseUp_ = 0; }
                if (progComposite_ != 0) { glDeleteProgram(progComposite_); progComposite_ = 0; }
                if (vao_ != 0) { glDeleteVertexArrays(1, &vao_); vao_ = 0; }
            }
        }
        eglMakeCurrent(eglDisplay_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (eglSurface_ != EGL_NO_SURFACE) {
            eglDestroySurface(eglDisplay_, eglSurface_);
            eglSurface_ = EGL_NO_SURFACE;
        }
        if (eglContext_ != EGL_NO_CONTEXT) {
            eglDestroyContext(eglDisplay_, eglContext_);
            eglContext_ = EGL_NO_CONTEXT;
        }
        // Do NOT call eglTerminate(EGL_DEFAULT_DISPLAY), which is process-global and shared with ArkUI!
        eglDisplay_ = EGL_NO_DISPLAY;
    }
    hasArtwork_ = false;
    lastFrameNs_ = 0;
}

void LumiaFluidStageRenderer::UploadPendingArtworkLocked() {
    if (!hasPendingArt_) {
        return;
    }
    hasPendingArt_ = false;
    if (hasArtwork_ && !pendingArt_.immediate) {
        std::swap(srcArtTex_, dstArtTex_);
        transitionMix_ = 0.0f;
    } else {
        transitionMix_ = 1.0f;
    }
    glBindTexture(GL_TEXTURE_2D, dstArtTex_);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    glTexImage2D(
        GL_TEXTURE_2D,
        0,
        GL_RGBA,
        static_cast<GLsizei>(pendingArt_.width),
        static_cast<GLsizei>(pendingArt_.height),
        0,
        GL_RGBA,
        GL_UNSIGNED_BYTE,
        pendingArt_.rgba.data()
    );
    if (!hasArtwork_ || pendingArt_.immediate) {
        glBindTexture(GL_TEXTURE_2D, srcArtTex_);
        glTexImage2D(
            GL_TEXTURE_2D,
            0,
            GL_RGBA,
            static_cast<GLsizei>(pendingArt_.width),
            static_cast<GLsizei>(pendingArt_.height),
            0,
            GL_RGBA,
            GL_UNSIGNED_BYTE,
            pendingArt_.rgba.data()
        );
    }
    hasArtwork_ = true;
    pendingArt_.rgba.clear();
}

void LumiaFluidStageRenderer::RenderFrame(long long timestampNs) {
    if (shutdownRequested_.load()) {
        ReleaseGlAndEgl();
        return;
    }
    if (!EnsureEglInitialized()) {
        return;
    }

    float dt = 1.0f / 60.0f;
    if (lastFrameNs_ > 0 && timestampNs > lastFrameNs_) {
        dt = static_cast<float>(timestampNs - lastFrameNs_) * 1e-9f;
        dt = std::clamp(dt, 0.001f, 0.10f);
    }
    lastFrameNs_ = timestampNs;
    animTimeSec_ += dt;

    FluidStageParams snapshot{};
    uint64_t surfW = 0;
    uint64_t surfH = 0;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        snapshot = params_;
        surfW = surfaceWidth_;
        surfH = surfaceHeight_;
        UploadPendingArtworkLocked();
    }

    if (surfW == 0 || surfH == 0) {
        return;
    }
    if (surfaceDirty_.exchange(false)) {
        EnsureOffscreenTargets();
    }

    if (transitionMix_ < 1.0f) {
        transitionMix_ = std::min(1.0f, transitionMix_ + dt / 0.55f);
    }
    currentLyricsMode_ += (snapshot.targetLyricsMode - currentLyricsMode_) * std::min(1.0f, dt * 6.5f);

    glBindVertexArray(vao_);
    glDisable(GL_DEPTH_TEST);
    glDisable(GL_BLEND);

    // Pass 1: 4-layer rotating fluid base
    glBindFramebuffer(GL_FRAMEBUFFER, targetFluid_.fbo);
    glViewport(0, 0, targetFluid_.width, targetFluid_.height);
    glUseProgram(progFluid_);
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, srcArtTex_);
    glUniform1i(glGetUniformLocation(progFluid_, "uSourceArtTex"), 0);
    glActiveTexture(GL_TEXTURE1);
    glBindTexture(GL_TEXTURE_2D, dstArtTex_);
    glUniform1i(glGetUniformLocation(progFluid_, "uDestArtTex"), 1);
    glUniform4fv(glGetUniformLocation(progFluid_, "uFallbackColors"), 4, snapshot.fallbackColors.data());
    glUniform2f(glGetUniformLocation(progFluid_, "uResolution"), static_cast<float>(targetFluid_.width), static_cast<float>(targetFluid_.height));
    glUniform1f(glGetUniformLocation(progFluid_, "uTime"), animTimeSec_);
    glUniform1f(glGetUniformLocation(progFluid_, "uTransitionMix"), transitionMix_);
    glUniform1f(glGetUniformLocation(progFluid_, "uHasArtwork"), hasArtwork_ ? 1.0f : 0.0f);
    glUniform1f(glGetUniformLocation(progFluid_, "uAudioBass"), snapshot.audioBass);
    glUniform1f(glGetUniformLocation(progFluid_, "uAudioMid"), snapshot.audioMid);
    glUniform1f(glGetUniformLocation(progFluid_, "uAudioHi"), snapshot.audioHi);
    glDrawArrays(GL_TRIANGLES, 0, 3);

    // Pass 2: Dual-Kawase downsample 1
    glBindFramebuffer(GL_FRAMEBUFFER, targetDown1_.fbo);
    glViewport(0, 0, targetDown1_.width, targetDown1_.height);
    glUseProgram(progKawaseDown_);
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, targetFluid_.tex);
    glUniform1i(glGetUniformLocation(progKawaseDown_, "uSrcTex"), 0);
    glUniform2f(glGetUniformLocation(progKawaseDown_, "uHalfPixel"), 0.5f / targetFluid_.width, 0.5f / targetFluid_.height);
    glUniform1f(glGetUniformLocation(progKawaseDown_, "uOffset"), 2.2f);
    glDrawArrays(GL_TRIANGLES, 0, 3);

    // Pass 3: Dual-Kawase downsample 2
    glBindFramebuffer(GL_FRAMEBUFFER, targetDown2_.fbo);
    glViewport(0, 0, targetDown2_.width, targetDown2_.height);
    glBindTexture(GL_TEXTURE_2D, targetDown1_.tex);
    glUniform2f(glGetUniformLocation(progKawaseDown_, "uHalfPixel"), 0.5f / targetDown1_.width, 0.5f / targetDown1_.height);
    glUniform1f(glGetUniformLocation(progKawaseDown_, "uOffset"), 2.8f);
    glDrawArrays(GL_TRIANGLES, 0, 3);

    // Pass 4: Dual-Kawase upsample 1
    glBindFramebuffer(GL_FRAMEBUFFER, targetUp1_.fbo);
    glViewport(0, 0, targetUp1_.width, targetUp1_.height);
    glUseProgram(progKawaseUp_);
    glBindTexture(GL_TEXTURE_2D, targetDown2_.tex);
    glUniform1i(glGetUniformLocation(progKawaseUp_, "uSrcTex"), 0);
    glUniform2f(glGetUniformLocation(progKawaseUp_, "uHalfPixel"), 0.5f / targetDown2_.width, 0.5f / targetDown2_.height);
    glUniform1f(glGetUniformLocation(progKawaseUp_, "uOffset"), 2.4f);
    glDrawArrays(GL_TRIANGLES, 0, 3);

    // Pass 5: Pinch swirl + Vibrance + Velvet anti-clip + adaptive scrim + dithering -> Screen
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    glViewport(0, 0, static_cast<GLsizei>(surfW), static_cast<GLsizei>(surfH));
    glUseProgram(progComposite_);
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, targetUp1_.tex);
    glUniform1i(glGetUniformLocation(progComposite_, "uBgTex"), 0);
    glUniform2f(glGetUniformLocation(progComposite_, "uResolution"), static_cast<float>(surfW), static_cast<float>(surfH));
    glUniform1f(glGetUniformLocation(progComposite_, "uTime"), animTimeSec_);
    glUniform1f(glGetUniformLocation(progComposite_, "uScrimStrength"), snapshot.scrimStrength);
    glUniform1f(glGetUniformLocation(progComposite_, "uBgSaturation"), snapshot.bgSaturation);
    glUniform1f(glGetUniformLocation(progComposite_, "uBgContrast"), snapshot.bgContrast);
    glUniform1f(glGetUniformLocation(progComposite_, "uLyricsMode"), currentLyricsMode_);
    glDrawArrays(GL_TRIANGLES, 0, 3);

    if (!eglSwapBuffers(eglDisplay_, eglSurface_)) {
        EGLint err = eglGetError();
        if (err == EGL_BAD_SURFACE || err == EGL_CONTEXT_LOST) {
            ReleaseGlAndEgl();
        }
    }
}

} // namespace lumia
