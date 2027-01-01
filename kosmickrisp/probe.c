// Check a driver with the same Vulkan loader used by Wine.
#include <dlfcn.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

typedef void *(*ProcAddr)(void *, const char *);

// Vulkan 1.3 ABI declarations used by this standalone probe.
typedef struct {
    int type;
    const void *next;
    const char *app;
    uint32_t appVersion;
    const char *engine;
    uint32_t engineVersion, api;
} AppInfo;

typedef struct {
    int type;
    const void *next;
    uint32_t flags;
    const AppInfo *app;
    uint32_t layers;
    const char *const *layerNames;
    uint32_t extensions;
    const char *const *extensionNames;
} InstanceInfo;

// Only the prefix of VkPhysicalDeviceProperties is read. Reserve space for the full structure.
typedef union {
    struct {
        uint32_t api, driver, vendor, device, type;
        char name[256];
    } info;
    uint64_t storage[128];
} Properties;

static int fail(const char *reason) {
    fprintf(stderr, "%s\n", reason);
    return 1;
}

static int inspect_device(ProcAddr proc, void *instance) {
    int (*enumerate)(void *, uint32_t *, void **) = proc(instance, "vkEnumeratePhysicalDevices");
    void (*getProperties)(void *, Properties *) = proc(instance, "vkGetPhysicalDeviceProperties");
    void (*getFeatures)(void *, uint32_t *) = proc(instance, "vkGetPhysicalDeviceFeatures");
    if (!enumerate || !getProperties || !getFeatures) return fail("missing Vulkan device functions");

    uint32_t count = 1;
    void *device = NULL;
    if (enumerate(instance, &count, &device) < 0 || !count || !device) return fail("no GPU found");

    Properties properties = {0};
    getProperties(device, &properties);
    // fillModeNonSolid is the 14th VkBool32 in VkPhysicalDeviceFeatures.
    uint32_t features[55] = {0};
    getFeatures(device, features);
    uint32_t api = properties.info.api;
    printf("device=%.256s\napi=%u.%u.%u\nfillModeNonSolid=%u\n", properties.info.name,
           (api >> 22) & 0x7f, (api >> 12) & 0x3ff, api & 0xfff, features[13]);
    return 0;
}

int main(int argc, char **argv) {
    if (argc != 2) {
        fprintf(stderr, "usage: probe <folder>\n");
        return 2;
    }
    char path[PATH_MAX];
    if (snprintf(path, sizeof path, "%s/kosmickrisp_icd.json", argv[1]) >= PATH_MAX)
        return fail("driver path too long");
    if (setenv("VK_DRIVER_FILES", path, 1) != 0) return fail("could not select Vulkan driver");
    if (snprintf(path, sizeof path, "%s/libvulkan.1.dylib", argv[1]) >= PATH_MAX)
        return fail("loader path too long");
    void *loader = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!loader) return fail(dlerror());
    ProcAddr proc = (ProcAddr)dlsym(loader, "vkGetInstanceProcAddr");
    if (!proc) return fail("missing vkGetInstanceProcAddr");

    int (*create)(const InstanceInfo *, const void *, void **) = proc(NULL, "vkCreateInstance");
    if (!create) return fail("missing vkCreateInstance");
    AppInfo app = {.app = "GPTK Patcher Tool", .appVersion = 1, .api = (1u << 22) | (3u << 12)};
    InstanceInfo info = {.type = 1, .app = &app};
    void *instance = NULL;
    int result = create(&info, NULL, &instance);
    if (result != 0 || !instance) {
        fprintf(stderr, "vkCreateInstance failed: %d\n", result);
        return 1;
    }
    void (*destroy)(void *, const void *) = proc(instance, "vkDestroyInstance");
    if (!destroy) return fail("missing vkDestroyInstance");
    int status = inspect_device(proc, instance);
    destroy(instance, NULL);
    return status;
}
