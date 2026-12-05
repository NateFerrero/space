#define _POSIX_C_SOURCE 200809L
#include <epoxy/gl.h>
#include <epoxy/egl.h>
#include <math.h>
#include <png.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "stb/stb_image_write.h"

typedef struct DfHeadlessCtx {
    EGLDisplay display;
    EGLContext context;
    EGLSurface surface;
    GLuint fbo;
    GLuint color_tex;
    int width;
    int height;
} DfHeadlessCtx;

DfHeadlessCtx* df_headless_create(int width, int height) {
    DfHeadlessCtx* ctx = calloc(1, sizeof(DfHeadlessCtx));
    if (!ctx) return NULL;
    ctx->width = width;
    ctx->height = height;

    PFNEGLGETPLATFORMDISPLAYEXTPROC get_plat =
        (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");
    if (get_plat) {
        ctx->display = get_plat(EGL_PLATFORM_SURFACELESS_MESA, EGL_DEFAULT_DISPLAY, NULL);
    }
    if (ctx->display == EGL_NO_DISPLAY) {
        ctx->display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    }
    if (ctx->display == EGL_NO_DISPLAY) {
        fprintf(stderr, "headless: eglGetDisplay failed\n");
        free(ctx);
        return NULL;
    }

    EGLint major = 0, minor = 0;
    if (!eglInitialize(ctx->display, &major, &minor)) {
        fprintf(stderr, "headless: eglInitialize failed\n");
        free(ctx);
        return NULL;
    }

    if (!eglBindAPI(EGL_OPENGL_API)) {
        fprintf(stderr, "headless: eglBindAPI(EGL_OPENGL_API) failed\n");
        eglTerminate(ctx->display);
        free(ctx);
        return NULL;
    }

    static const EGLint cfg_attribs[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT,
        EGL_RED_SIZE, 8,
        EGL_GREEN_SIZE, 8,
        EGL_BLUE_SIZE, 8,
        EGL_ALPHA_SIZE, 8,
        EGL_NONE
    };
    EGLConfig config = NULL;
    EGLint num_cfg = 0;
    if (!eglChooseConfig(ctx->display, cfg_attribs, &config, 1, &num_cfg) || num_cfg == 0) {
        static const EGLint fallback_attribs[] = {
            EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT,
            EGL_NONE
        };
        if (!eglChooseConfig(ctx->display, fallback_attribs, &config, 1, &num_cfg) || num_cfg == 0) {
            fprintf(stderr, "headless: eglChooseConfig failed\n");
            eglTerminate(ctx->display);
            free(ctx);
            return NULL;
        }
    }

    static const EGLint ctx_attribs[] = {
        EGL_CONTEXT_MAJOR_VERSION, 4,
        EGL_CONTEXT_MINOR_VERSION, 3,
        EGL_CONTEXT_OPENGL_PROFILE_MASK, EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT,
        EGL_NONE
    };
    ctx->context = eglCreateContext(ctx->display, config, EGL_NO_CONTEXT, ctx_attribs);
    if (ctx->context == EGL_NO_CONTEXT) {
        fprintf(stderr, "headless: eglCreateContext(4.3 core) failed\n");
        eglTerminate(ctx->display);
        free(ctx);
        return NULL;
    }

    ctx->surface = EGL_NO_SURFACE;
    if (!eglMakeCurrent(ctx->display, EGL_NO_SURFACE, EGL_NO_SURFACE, ctx->context)) {
        static const EGLint pb_attribs[] = { EGL_WIDTH, 16, EGL_HEIGHT, 16, EGL_NONE };
        ctx->surface = eglCreatePbufferSurface(ctx->display, config, pb_attribs);
        if (ctx->surface == EGL_NO_SURFACE ||
            !eglMakeCurrent(ctx->display, ctx->surface, ctx->surface, ctx->context)) {
            fprintf(stderr, "headless: eglMakeCurrent failed\n");
            eglDestroyContext(ctx->display, ctx->context);
            eglTerminate(ctx->display);
            free(ctx);
            return NULL;
        }
    }

    glGenTextures(1, &ctx->color_tex);
    glBindTexture(GL_TEXTURE_2D, ctx->color_tex);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, width, height, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);

    glGenFramebuffers(1, &ctx->fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, ctx->fbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, ctx->color_tex, 0);
    GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    if (status != GL_FRAMEBUFFER_COMPLETE) {
        fprintf(stderr, "headless: FBO incomplete (0x%x)\n", status);
    }

    return ctx;
}

uint32_t df_headless_fbo(const DfHeadlessCtx* ctx) {
    return ctx ? (uint32_t)ctx->fbo : 0;
}

bool df_headless_save_png(const DfHeadlessCtx* ctx, const char* path, float* out_mean_luma) {
    if (!ctx) return false;
    size_t nbytes = (size_t)ctx->width * (size_t)ctx->height * 4;
    uint8_t* pixels = malloc(nbytes);
    if (!pixels) return false;

    glBindFramebuffer(GL_FRAMEBUFFER, ctx->fbo);
    glPixelStorei(GL_PACK_ALIGNMENT, 1);
    glReadPixels(0, 0, ctx->width, ctx->height, GL_RGBA, GL_UNSIGNED_BYTE, pixels);

    size_t row_bytes = (size_t)ctx->width * 4;
    uint8_t* tmp = malloc(row_bytes);
    if (tmp) {
        for (int y = 0; y < ctx->height / 2; y++) {
            uint8_t* r0 = pixels + (size_t)y * row_bytes;
            uint8_t* r1 = pixels + (size_t)(ctx->height - 1 - y) * row_bytes;
            memcpy(tmp, r0, row_bytes);
            memcpy(r0, r1, row_bytes);
            memcpy(r1, tmp, row_bytes);
        }
        free(tmp);
    }

    if (out_mean_luma) {
        double sum = 0.0;
        size_t count = (size_t)ctx->width * (size_t)ctx->height;
        for (size_t i = 0; i < count; i++) {
            double r = pixels[i * 4 + 0] / 255.0;
            double g = pixels[i * 4 + 1] / 255.0;
            double b = pixels[i * 4 + 2] / 255.0;
            sum += 0.2126 * r + 0.7152 * g + 0.0722 * b;
        }
        *out_mean_luma = (float)(sum / (double)count);
    }

    int ok = stbi_write_png(path, ctx->width, ctx->height, 4, pixels, (int)row_bytes);
    free(pixels);
    return ok != 0;
}

void df_headless_gl_finish(void) {
    glFinish();
}

void df_headless_destroy(DfHeadlessCtx* ctx) {
    if (!ctx) return;
    if (ctx->fbo) glDeleteFramebuffers(1, &ctx->fbo);
    if (ctx->color_tex) glDeleteTextures(1, &ctx->color_tex);
    eglMakeCurrent(ctx->display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    if (ctx->surface != EGL_NO_SURFACE) eglDestroySurface(ctx->display, ctx->surface);
    if (ctx->context != EGL_NO_CONTEXT) eglDestroyContext(ctx->display, ctx->context);
    if (ctx->display != EGL_NO_DISPLAY) eglTerminate(ctx->display);
    free(ctx);
}
