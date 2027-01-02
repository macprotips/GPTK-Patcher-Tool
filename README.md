# GPTK Patcher Tool

Update the Game Porting Toolkit (GPTK), DXMT or DXVK in CrossOver and NotProton.
Install KosmicKrisp alongside CrossOver’s existing MoltenVK driver.

**[Download the latest release](https://github.com/macprotips/GPTK-Patcher-Tool/releases/latest)** · Signed and notarized for macOS

## Requirements

- A Mac with Apple silicon running macOS 14 or later. GPTK 4 requires macOS 15 or later.
- CrossOver 25, 26 or Preview 27. Open CrossOver once before patching.

## Patch CrossOver

1. Choose **CrossOver** and check which copy is selected.
2. Choose **Duplicate** to keep the original intact, or **Patch Existing** to update it in place.
3. Drag the files you want to install into the window. Leave other layers set to **Unchanged**.
4. Save your game progress, then click **Patch CrossOver**.

DXMT, DXVK and KosmicKrisp support is in beta. Only import files you trust.
The patcher runs KosmicKrisp during import to check compatibility.

| Layer | Download |
| --- | --- |
| GPTK | The Game Porting Toolkit `.dmg` from Apple Developer Downloads. |
| [DXMT](https://github.com/3Shain/dxmt/releases) | The DXMT release archive. |
| [DXVK](https://github.com/Sikarugir-App/dxvk/releases) | Gcenx’s DXVK `.tar.gz`. Version 1.10.3 works with MoltenVK. For DXVK 2.x or later, use KosmicKrisp for your bottle’s architecture. |
| [KosmicKrisp](https://github.com/Sikarugir-App/mesa-kosmickrisp/releases) | Use `kosmickrisp-arm64.zip` for ARM64 bottles in Preview or `kosmickrisp-x86_64.zip` for Intel bottles. Import both from the same release to cover both. Requires macOS 26 or later. |

For 64-bit DXVK games in ARM64 bottles, use a release with ARM64X. If you imported it in 1.4.3 or earlier, add the archive again and repatch.

## After patching

- **Graphics Settings** lets you set a frame rate cap, the Metal Performance HUD and Metal 4. Bottle settings override app defaults. Set DLSS in CrossOver for each bottle.
- If macOS reports a damaged app, right-click the copy under **Already Patched Versions** and choose **Repair Launch**.
- To switch back to the existing MoltenVK driver, choose **Remove KosmicKrisp**. DXVK 2.x and later may stop working. Select DXVK 1.x to use MoltenVK.

To undo a patch, delete the duplicate or reinstall CrossOver if you patched in place.
CrossOver updates can overwrite patches.

## NotProton

Set up CrossOver in NotProton first. Choosing **NotProton** patches that CrossOver in place
and updates NotProton’s copy. You can enable KosmicKrisp or adjust the D3DMetal frame rate
cap and Metal 4 per game. Steam may need to restart to save these settings.

## Build and test

Install Xcode in `/Applications`. Building the Vulkan loader also requires CMake.

```sh
scripts/build-vulkan-loader.sh   # Once, for KosmicKrisp support
scripts/run-app.sh
scripts/test.sh
"build/GPTK Patcher Tool.app/Contents/MacOS/GPTKPatcher" --cli --help
```

[MIT license](LICENSE) · [Credits](CREDITS.md)

Apple distributes GPTK separately. CodeWeavers does not support patched copies of CrossOver.
