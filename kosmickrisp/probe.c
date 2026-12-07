// Starts a KosmicKrisp build the way Wine would and reports what it offers, so the app can tell
// a working build from a broken one, and one that runs DXVK 2.x from one that cannot.
// Usage: probe <folder holding libvulkan.1.dylib and kosmickrisp_icd.json>. Runs as x86_64.
#include <dlfcn.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

typedef void *(*ProcAddr)(void *, const char *);
typedef struct { int type; const void *next; const char *app; uint32_t appVersion; const char *engine; uint32_t engineVersion; uint32_t api; } AppInfo;
typedef struct { int type; const void *next; uint32_t flags; const AppInfo *app; uint32_t layers; const char *const *layerNames; uint32_t extensions; const char *const *extensionNames; } InstanceInfo;
// The start of VkPhysicalDeviceProperties: apiVersion, driverVersion, vendorID, deviceID, deviceType, deviceName[256].
typedef struct { uint32_t api, driver, vendor, device, type; char name[256]; } Properties;

int main(int argc, char **argv) {
    char path[PATH_MAX];
    if (argc != 2) { fprintf(stderr, "usage: probe <folder>\n"); return 2; }
    snprintf(path, sizeof path, "%s/kosmickrisp_icd.json", argv[1]);
    setenv("VK_DRIVER_FILES", path, 1);
    snprintf(path, sizeof path, "%s/libvulkan.1.dylib", argv[1]);
    void *loader = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!loader) { fprintf(stderr, "%s\n", dlerror()); return 1; }
    ProcAddr proc = (ProcAddr)dlsym(loader, "vkGetInstanceProcAddr");

    AppInfo app = {0, NULL, "GPTK Patcher Tool", 1, NULL, 0, (1u << 22) | (3u << 12)};
    InstanceInfo info = {1, NULL, 0, &app, 0, NULL, 0, NULL};
    void *instance = NULL;
    int (*create)(const InstanceInfo *, const void *, void **) = proc(NULL, "vkCreateInstance");
    int result = create(&info, NULL, &instance);
    if (result != 0) { fprintf(stderr, "vkCreateInstance failed: %d\n", result); return 1; }
    uint32_t count = 1;
    void *device = NULL;
    int (*enumerate)(void *, uint32_t *, void **) = proc(instance, "vkEnumeratePhysicalDevices");
    if (enumerate(instance, &count, &device) < 0 || count == 0) { fprintf(stderr, "no GPU found\n"); return 1; }

    char properties[1024];
    void (*getProperties)(void *, void *) = proc(instance, "vkGetPhysicalDeviceProperties");
    getProperties(device, properties);
    Properties *p = (Properties *)properties;
    // VkPhysicalDeviceFeatures is 55 VkBool32s; fillModeNonSolid is the 14th.
    uint32_t features[64] = {0};
    void (*getFeatures)(void *, void *) = proc(instance, "vkGetPhysicalDeviceFeatures");
    getFeatures(device, features);
    printf("device=%s\napi=%u.%u.%u\nfillModeNonSolid=%u\n", p->name, p->api >> 22, (p->api >> 12) & 0x3ff, p->api & 0xfff, features[13]);
    return 0;
}
