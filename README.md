# GPTK Patcher Tool

Swaps the Game Porting Toolkit, DXMT, DXVK and MoltenVK inside CrossOver and NotProton for newer
builds and adds KosmicKrisp. CrossOver keeps control of DLSS and MetalFX.

**[Download](https://github.com/macprotips/GPTK-Patcher-Tool/releases/latest)** (signed and
notarized). DXMT, DXVK and Vulkan support is beta.

<p align="center"><img src="docs/screenshot.webp" width="640" alt="GPTK Patcher Tool patching CrossOver 26.3"></p>

## You need

- macOS 14 or later on Apple silicon. GPTK 4 betas 3 and 4 require macOS 15 or later.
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
update wipes the patch, so a duplicate is the safer choice.

Originals are kept beside the replacements as `.stock`, and a failed or cancelled patch rolls back.

## After a CrossOver update

Check the app's path and build, especially if you have more than one Preview installed.
**Bundled D3DMetal** shows the version inside the selected app. The patcher refreshes this
when you return to its window. A game can still use a different backend or a custom framework.

The toolkit starts on **Unchanged**. To replace it, choose a stored toolkit or import an image.
For an older compatible toolkit, choose **Duplicate** to try it without changing the original.
Review the versions and choose **Downgrade Anyway** to proceed. Cancel makes no changes.
Approval applies to this operation only. The command line requires an explicit toolkit and
`--allow-downgrade`. With `--notproton`, that also approves the listed version change on
linked runners. Recheck what games need before downgrading.

Compatibility checks always apply. For example, the December 11 Preview needs both Intel and
ARM64 support, even if every bottle is currently set to Intel. GPTK 4 beta 3 lacks ARM64 support,
so it cannot replace beta 4 there. On Intel-only CrossOver 26.3, the patcher can use the original
Intel backup and Wine files to tell that the extra ARM64 files from a beta 4 patch are optional.

**Review Overrides** lists detected `D3DMETAL_FRAMEWORK_PATH` settings. For CrossOver this
includes the app, user settings and discovered bottles. For NotProton it checks the most recent
Steam account's saved launch options. Unexpected paths block toolkit installation. In the app
you can explicitly keep a particular bottle or game's nonempty path for the next patch. That
game may keep using another framework. Other components can be updated with GPTK unchanged.

If a path is obsolete, quit the affected program, choose **Remove This Override** and relaunch
the game. The patcher shows the backup location. A shared bottle can affect both CrossOver
and Preview. Managed bottles are read-only here. Duplicate mode protects the source app's
defaults. Removing an app default in **Patch Existing** modifies and locally signs that app.
Check external launchers separately for variables passed only when a game starts.

The December 11 Preview includes a separate GPTK 3. With D3DMetal selected,
`CX_GRAPHICS_BACKEND_VERSION=3` can select that copy in an Intel bottle. In our ARM64
test, the same setting loaded Wine's graphics libraries. The patcher reports this selection
and leaves it intact. Check the bottle's Graphics setting if you expect GPTK 4. Auto can
choose a different backend for each game.

## Switching bottle types

The December 11 Preview converter changes Windows system files inside the bottle. The patcher
installs GPTK in the CrossOver app. A normal Intel ↔ ARM64 switch does not require repatching.
Let CrossOver finish the conversion before changing settings. Check **Review Overrides** if a
game stops launching. A custom path can survive conversion even when the framework only runs
on Intel. Back up the bottle before switching. In testing, conversion replaced manually added
`d3d11.dll` and `nvngx.dll` in `system32`. Files beside the test game survived. The patcher
does not install those DLLs into bottles. Let Wine finish restarting before testing a game.

On builds with ARM64 Wine, keeping a detected per-bottle framework path during a GPTK install
requires an absolute path to a framework binary with both Intel and ARM64 support. This check
does not change the bottle. External launchers can supply additional settings at launch.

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

KosmicKrisp is LunarG's Vulkan driver for Apple Silicon and needs macOS 26 or later. Get
`kosmickrisp-x86_64.zip` from [Gcenx's KosmicKrisp](https://github.com/Sikarugir-App/mesa-kosmickrisp/releases).
The app tests each build on your GPU when you add it, and tells you if a DXVK and KosmicKrisp pair
won't work together.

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

Trash a duplicate. For an in-place patch, download CrossOver again from CodeWeavers. The window
checks bottle settings automatically. It changes them only when you explicitly apply settings
or remove an override. The CLI can also apply settings with `--bottle`.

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
