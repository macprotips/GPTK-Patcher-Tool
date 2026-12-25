// Wine loads its Vulkan driver as libMoltenVK.dylib and looks in its own folder first. This
// library sits there and hands Wine KosmicKrisp when KOSMICKRISP=1, or CrossOver's MoltenVK.
// It exports the three functions Wine looks up by name; everything else comes through them.
// Build: clang -dynamiclib -arch x86_64 -arch arm64 switch.c -o libMoltenVK.dylib
#include <dlfcn.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef void *(*ProcAddr)(void *, const char *);
typedef int (*CreateSurface)(void *, const void *, const void *, void *);
static ProcAddr instance_proc, device_proc;
static CreateSurface metal_surface;

static void *open_driver(const char *path) {
    void *lib = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!lib) fprintf(stderr, "KosmicKrisp switch: %s\n", dlerror());
    return lib;
}

__attribute__((constructor)) static void choose(void) {
    Dl_info self;
    char root[PATH_MAX], path[PATH_MAX];
    if (!dladdr((void *)choose, &self)) return;
    // lib/wine/<arch>-unix/ is three levels below the folder that holds lib64, or in
    // CrossOver Preview lib/x86_64 and lib/aarch64.
    strlcpy(root, self.dli_fname, sizeof root);
    for (int i = 0; i < 4; i++) {
        char *slash = strrchr(root, '/');
        if (!slash) return;
        *slash = '\0';
    }

#if defined(__arm64__)
    const char *base = "lib/aarch64";
#else
    const char *base = "lib/x86_64";
#endif
    snprintf(path, sizeof path, "%s/lib64/libMoltenVK.dylib", root);
    if (access(path, R_OK) == 0) base = "lib64";

    void *lib = NULL;
    const char *wanted = getenv("KOSMICKRISP");
    if (wanted && strcmp(wanted, "1") == 0) {
        if (__builtin_available(macOS 26, *)) {
            snprintf(path, sizeof path, "%s/%s/kosmickrisp/kosmickrisp_icd.json", root, base);
            if (access(path, R_OK) == 0) {
                setenv("VK_DRIVER_FILES", path, 0);   // a driver chosen by hand still wins
                // Game fixes in the build's .conf files, for builds that read them.
                snprintf(path, sizeof path, "%s/%s/kosmickrisp", root, base);
                setenv("DRIRC_CONFIGDIR", path, 0);
                snprintf(path, sizeof path, "%s/%s/kosmickrisp/libvulkan.1.dylib", root, base);
                lib = open_driver(path);
            } else {
                fprintf(stderr, "KosmicKrisp switch: KosmicKrisp is not installed, using MoltenVK\n");
            }
        } else {
            fprintf(stderr, "KosmicKrisp switch: KosmicKrisp needs macOS 26, using MoltenVK\n");
        }
    }
    if (!lib) {
        snprintf(path, sizeof path, "%s/%s/libMoltenVK.dylib", root, base);
        lib = open_driver(path);
    }
    if (!lib) return;
    instance_proc = (ProcAddr)dlsym(lib, "vkGetInstanceProcAddr");
    device_proc = (ProcAddr)dlsym(lib, "vkGetDeviceProcAddr");
    metal_surface = (CreateSurface)dlsym(lib, "vkCreateMetalSurfaceEXT");
}

__attribute__((visibility("default"))) void *vkGetInstanceProcAddr(void *instance, const char *name) {
    return instance_proc ? instance_proc(instance, name) : NULL;
}

__attribute__((visibility("default"))) void *vkGetDeviceProcAddr(void *device, const char *name) {
    return device_proc ? device_proc(device, name) : NULL;
}

// What Wine's Mac driver draws a Vulkan window with. Without it Wine offers games no surface.
__attribute__((visibility("default"))) int vkCreateMetalSurfaceEXT(void *instance, const void *info,
                                                                   const void *allocator, void *surface) {
    return metal_surface ? metal_surface(instance, info, allocator, surface) : -7;   // VK_ERROR_EXTENSION_NOT_PRESENT
}
