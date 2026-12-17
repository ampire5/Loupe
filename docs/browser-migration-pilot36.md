# Pilot 36 browser migration audit

## Decision

Keep the native presentation available. Removing it today breaks navigation from Start
and removes recovery when WebKit fails. Keep domain and command tests independent
of the rendering technology. The measurements are in [the bench report](bench/2026-12-17-browser-pilot36.md).

| Path | Current owner | Gate for retiring native presentation |
|---|---|---|
| Folders, Places, Recent, Favorites, Sessions | DirectFolderHost, WebFilePilot.gridSurface and the shared grid | Retain selection, anchor, search, folder history and focus through suspend, reload and handoff |
| Start | MissionStartPage and WebFilePilot | ViewerWindowController.navigateFromStart still calls handoffFolder for Compare and Tools. Route the picker and tool chooser through independent handlers first |
| Everything, Web Images, Library | DirectToolPage mounts native tool content | Keep embedded tools. Replace the transition used when a tool cannot supply a page with an explicit recovery state |
| Photos | DirectFolderHost and PhotosBrowserSource | Verify real albums, permission changes, viewer return and ordering with an authorized library. Two live tests are skipped here |
| Commands, prompts and pointer buttons | ViewerWindowController and MouseButtons | Migrate remaining HomeBrowserView-specific targets such as withFocusedFiles and showBrowserPrompt to a command target. Keep native dialogs, keyboard routing and undo |
| Recovery | WebFilePilot.onFailure and processTerminated | Test content process loss twice. The second failure still routes back through native browsing. Recover state and provide retry before deletion |
| Full screen | ViewerCommandPanel, WindowToolbarRevealController and AppKit | Verify menu edge, pinned tabs, inactive displays, numeric editing and tab dragging on real displays. Synthetic motion cannot validate the macOS menu transition |
| View adapters | BrowserSourceTarget and LoupeHomeSource.view | Remove view-specific adapters last. A comment mentioning HomeBrowserView in FolderBrowserSource is not a type dependency |

## FrameScrub reuse

HomeScreenWeb depends on HomeScreenModel. Its document, grid, image window,
range scheduling and patches can be shared without importing the HomeScreenKit
presentation target. Keep navigation history and selection in the model. Supply a
FrameScrub host for media identity, readiness, metadata, thumbnail bytes, opening
and keyboard actions. Leave Loupe's database, saved upscales, viewer commands,
Photos authorization and path policy in Loupe. The two-entry index cache is
still app-local. Generalize it only after testing FrameScrub's revision and
invalidation semantics. No FrameScrub integration is claimed here.

## Removal order

1. Move the two Start routes and remaining file commands behind view-independent targets.
2. Exercise equivalent recovery, selection and accessibility paths with the old view disabled.
3. Check real Photos, drag between windows, VoiceOver, system menu behavior and Intel latency.
4. Remove only obsolete presentation and its layout-only tests. Preserve model, keyboard,
   filesystem, recovery, session and shared browser contract tests.
