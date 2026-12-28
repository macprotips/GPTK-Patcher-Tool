# GPTK Patcher Tool

Swaps the Game Porting Toolkit, DXMT, DXVK and MoltenVK inside CrossOver and NotProton for newer
builds, and adds KosmicKrisp.

**[Download](https://github.com/macprotips/GPTK-Patcher-Tool/releases/latest)** (signed and
notarized). DXMT, DXVK and Vulkan support is beta.

<p align="center"><img src="docs/screenshot.webp" width="640" alt="GPTK Patcher Tool patching CrossOver 26.3"></p>

## You need

- macOS 14 or later, Apple Silicon. GPTK 4 needs macOS 15 or later.
- CrossOver 25, 26, or Preview 27, launched once and set up.
- A Game Porting Toolkit disk image from Apple's developer downloads.
- Optional: a [DXMT release](https://github.com/3Shain/dxmt/releases), a DXVK release (see
  [DXVK and KosmicKrisp](#dxvk-and-kosmickrisp)), or a KosmicKrisp build. A MoltenVK build is
  already included.

## Patching

1. Choose **CrossOver** when the app asks what you are patching. If CrossOver or a game is still
   running when you patch in place, the app offers to quit them.
2. The CrossOver in Applications is chosen for you. Drop a different `CrossOver.app`, and the
   toolkit `.dmg`, anywhere in the window or on the Dock icon. A `.zip` is unpacked for you.
3. Optional: add a DXMT, DXVK or Vulkan build. Anything left on *Unchanged* is not touched.
4. Pick **Duplicate** or **Patch Existing**, then click **Patch CrossOver**.

A duplicate is saved to `/Applications` under a name that lists what it carries, such as
`CrossOver (GPTK 4.0b3).app`. Patching in place changes your installed CrossOver, and a CrossOver
update wipes the patch, so a duplicate is the safer choice. A CrossOver patched in place while it
is still in Downloads moves to Applications.

Originals are kept beside the replacements as `.stock`, and a failed or cancelled patch rolls back.

## Older toolkits and custom paths

Installing an older GPTK than the one already in CrossOver asks you to confirm first; on the
command line, add `--allow-downgrade`. The app won't install a toolkit that would remove
something CrossOver needs, such as ARM64 support in CrossOver Preview.

A bottle or game can set `D3DMETAL_FRAMEWORK_PATH` to load D3DMetal from somewhere else, which
keeps it off the toolkit you patch in. The app warns about these before installing a toolkit.
**Review…** removes one, keeping a backup, or keeps it for the next patch.

In CrossOver Preview, switching a bottle between Intel and ARM64 doesn't need a new patch. A
bottle set to GPTK 3 in CrossOver's Graphics settings keeps using GPTK 3.

## DLSS

CrossOver's DLSS switch, in each bottle's settings, decides whether DLSS games use MetalFX. The
app adds the file those games look for. Copies patched with 1.4.1 or earlier had DLSS forced on
for every bottle; patching them again takes that out.

## Settings

Patched copies appear under **Already Patched Versions**. The gear sets the frame rate cap, the
Metal Performance HUD and Metal 4, for all bottles or for one bottle. A bottle's own setting wins.
Quit that CrossOver first. If macOS ever calls a patched copy damaged, right-click it and choose
**Repair Launch**.

## Vulkan games

Doom (2016), Wolfenstein II and Detroit: Become Human run on MoltenVK, not the toolkit or DXMT.
The included build covers Doom and Wolfenstein II. Detroit needs
[MoltenVK-Detroit](https://github.com/DiAvisoo/MoltenVK-Detroit/releases): drop in the `.zip` as
downloaded, and follow its instructions for the game-side fixes.

Doom also needs `+r_renderapi 1` in its Steam launch options. The first launch after a swap can
sit on a black screen for a few minutes while shaders compile.

## DXVK and KosmicKrisp

DXVK runs games whose bottle is set to DXVK in CrossOver, or that are set to DXVK in NotProton's
panel. Get the `dxvk-v….tar.gz` file from [Gcenx's DXVK](https://github.com/Sikarugir-App/dxvk/releases).
1.10.3 runs on MoltenVK; 2.x and later need KosmicKrisp.

After swapping in a MoltenVK or KosmicKrisp build, set 32-bit DirectX 10 and 11 games to DXMT.
On CrossOver's *Auto* setting many won't start. DXVK games need another DXVK too, because the one
that comes with CrossOver only runs on CrossOver's own MoltenVK. With MoltenVK, use
[DXVK-Sarek](https://github.com/pythonlover02/DXVK-Sarek/releases). Gcenx's 1.10.3 can't run
DirectX 9 games there.

KosmicKrisp is LunarG's Vulkan driver for Apple Silicon and needs macOS 26 or later. Get
`kosmickrisp-x86_64.zip` from [Gcenx's KosmicKrisp](https://github.com/Sikarugir-App/mesa-kosmickrisp/releases).
For CrossOver Preview's ARM64 bottles, add `kosmickrisp-arm64.zip` from the same release too.
The app tests each build on your GPU when you add it, and tells you if a DXVK and KosmicKrisp pair
won't work together.

CrossOver Preview comes with a newer DXMT than 0.80, and 32-bit games don't draw with 0.80 there.
Leave DXMT on *Unchanged* or use 0.81 or later. In Preview's ARM64 bottles, only 32-bit games
use DXVK.

Choose KosmicKrisp in the Vulkan menu. In a patched CrossOver every game then uses it, and
choosing a MoltenVK build takes it out again. Under NotProton, MoltenVK stays the default and
**KosmicKrisp…** turns KosmicKrisp on for one game at a time, in its Steam launch options.

## NotProton

Set up a CrossOver in NotProton first, then choose **NotProton** when the app opens. The CrossOver
NotProton uses is selected for you. Pick the versions and click **Patch NotProton**. NotProton's
copy of CrossOver is updated as well, so there is no need to reinstall it there.

A MoltenVK build also sets up the launch options its games need, and **D3DMetal Options** sets a
game's frame rate cap and Metal 4 on D3DMetal (toolkit 4.0 or later). Both edit Steam's launch
options, so Steam restarts to save them. If Steam is open, you can paste the MoltenVK options in yourself instead.
The DXMT cap is in NotProton's panel in Steam.

Patching can break games. Don't report those problems to the NotProton developers. To reset, use
**Remove Everything** in NotProton and set it up again.

## Undo

Trash a duplicate. For an in-place patch, download CrossOver again from CodeWeavers. Bottles only
change when you apply settings or remove a custom path.

## Building it

Swift Package Manager, SwiftUI, no dependencies. Needs a full Xcode in `/Applications`.

```sh
scripts/run-app.sh      # build and launch
scripts/test.sh         # regression checks
```

`scripts/build-moltenvk.sh standard` builds the included MoltenVK library,
`scripts/build-vulkan-loader.sh` the Vulkan loader KosmicKrisp needs, and `scripts/release.sh`
signs and notarizes. The command line interface is
`GPTK Patcher Tool.app/Contents/MacOS/GPTKPatcher --cli --help`.

## Licensing

MIT; see [LICENSE](LICENSE). Most of what this installs was written by other people, and
[CREDITS](CREDITS.md) says who. Apple's toolkit is not redistributed. CrossOver is CodeWeavers'
software and they do not support a patched copy.
