## file tree panel like in VSCode: shows the directory tree of the workspace
## root, folders are expanded/collapsed by click, files are opened by click,
## right-click opens the file operations menu (create, cut, copy, rename,
## delete, paste)

import std/[os, algorithm, strutils]
import pkg/sigui/[uibase, mouseArea, scrollArea, layouts, animations, windowCreation]
import pkg/toscel/[fonts, icons, transitions, colors, label, contextMenu, menuBar,
                   modalOverlay, panel, lineEdit, button, focus]
import ../logic/[configuration, file_openers, fileops]
import ./breadcrumbs

type
  TreeEntry = object
    name: string
    path: string
      ## full path of the entry
    relPath: string
      ## path relative to the tree root, in the form used by `expandedDirs`
    isDir: bool
    depth: int
    expanded: bool

  NameDialogKind* = enum
    ## what the name input dialog (shared by rename, new file and new folder)
    ## asks for
    ndkRename
    ndkNewFile
    ndkNewDir

  FileTree* = ref object of Uiobj
    rootPath*: Property[string]
      ## directory the tree displays
    currentFile*: Property[string]
      ## file highlighted as opened
    fileOpener* {.unprintable.}: Property[seq[FileOpener]]

    expandedDirs*: Property[seq[string]]
      ## paths of folders that show their children, relative to the tree root:
      ##   "dirname" expands <root>/dirname
      ##   "path/to/dirname" expands <root>/path/to/dirname

    contextMenu: ContextMenu
      ## context menu opened by right-click on an entry

    revision: Property[int] = 0.property
      ## incremented after file operations, rebuilds the tree on change

    # the name input dialog (rename / new file / new folder)
    nameDialog: ModalOverlay
    nameEdit: LineEdit
    nameDialogKind: NameDialogKind
    nameDialogTarget: string
      ## for rename: the path of the entry; for new file/folder: the directory
      ## to create the entry in
    nameDialogTitle: Property[string] = "".property

    # the delete confirmation dialog
    deleteDialog: ModalOverlay
    deleteTarget: string
    deleteConfirmText: Property[string] = "".property

registerComponent FileTree


const
  treeFontSize = 13'f32
  treeIconSize = 13'f32
  treeRowHeight = 24'f32
  treeIndentStep = 16'f32
    # indent per nesting level; files reserve the same space for the chevron
    # as folders do, so icons of different rows stay aligned
  treeChevronSpace = 4 + treeIconSize + 4


proc `<`(a, b: TreeEntry): bool = a.name < b.name


proc allExpandedDirsTo*(path: string): seq[string] =
  ## for something like "path/to/dir" returns @["path", "path/to", "path/to/dir"]
  var path = path
  result.insert path
  while true:
    var (head, _) = path.splitPath
    if head == "/" or head == "": break
    path = head
    result.insert path


proc visibleEntries(dir: string, dirRel: string, depth: int, expandedDirs: seq[string], result: var seq[TreeEntry]) =
  ## entries of `dir` (`dirRel` is `dir` relative to the tree root, "" for the root itself),
  ## descending into each expanded folder right after the folder itself, so children appear directly under it
  var folders: seq[TreeEntry] = @[]
  var files: seq[TreeEntry] = @[]

  for kind, path in walkDir(dir):
    let tail = path.splitPath.tail
    let relPath = (if dirRel == "": tail else: dirRel / tail)
    # `expandedDirs` contains paths relative to the tree root, like relPath
    let expanded = relPath in expandedDirs
    if kind in {pcDir, pcLinkToDir}:
      folders.add(TreeEntry(name: tail, path: path, relPath: relPath, isDir: true, depth: depth, expanded: expanded))
    else:
      files.add(TreeEntry(name: tail, path: path, relPath: relPath, isDir: false, depth: depth))

  for folder in sorted folders:
    result.add folder
    if folder.expanded:
      visibleEntries(folder.path, folder.relPath, depth + 1, expandedDirs, result)

  result.add sorted files


proc openNameDialog(this: FileTree, kind: NameDialogKind, target, title, initial: string) =
  ## opens the name input dialog for rename / new file / new folder
  this.nameDialogKind = kind
  this.nameDialogTarget = target
  this.nameDialogTitle[] = title
  this.nameEdit.text[] = initial
  this.nameDialog.opened[] = true
  setFocus this.nameEdit


proc confirmNameDialog(this: FileTree) =
  ## applies the name input dialog: renames the entry or creates a new file
  ## or folder; closes the dialog and rebuilds the tree on success
  let name = this.nameEdit.text[].strip
  var done = false
  case this.nameDialogKind
  of ndkRename: done = fileops.rename(this.nameDialogTarget, name)
  of ndkNewFile: done = fileops.createFile(this.nameDialogTarget, name)
  of ndkNewDir: done = fileops.createDir(this.nameDialogTarget, name)
  if done:
    this.nameDialog.opened[] = false
    this.revision[] = this.revision[] + 1


method init(this: FileTree) =
  procCall this.super.init()

  this.makeLayout:
    - UiRect.new:
      this.fill(parent)
      color = binding: colorTheme[].bgExplorer

    - Label.new:
      left = parent.left + 10
      centerY = parent.top + 16
      text = binding: locale[].tr"Files"
      fontSize = 13
      color = binding: colorTheme[].fgMuted

    # note: the ScrollArea itself is created once — putting it into a changable
    # child would delete and recreate it (with its scroll state) on every
    # content change, resetting the scroll position (e.g. after opening a file);
    # the changable child holds only the rows
    - ScrollArea.new:
      left = parent.left
      right = parent.right
      top = parent.top + 32
      bottom = parent.bottom

      # when the content shrinks (a folder is collapsed, a smaller workspace
      # root is opened) or the panel itself shrinks, the saved scroll offset
      # can point past the content — clamp it, so the panel doesn't show a
      # blank area
      #
      # note: each rebuild of the changable child passes through a state where
      # the fresh empty Layout is the only child of the ScrollArea — it sends
      # ChildAdded, scrollH is recalculated as 0. Clamping in that state would
      # reset the scroll offset on every rebuild, so clamp only when there is
      # actual content
      on this.scrollH.changed:
        if this.scrollH[] > 0:
          this.targetY[] = this.targetY[].clamp(0, (this.scrollH[] - this.h[]).max(0))

      on this.h.changed:
        if this.scrollH[] > 0:
          this.targetY[] = this.targetY[].clamp(0, (this.scrollH[] - this.h[]).max(0))

      --- Layout.col:  # the tree, recreated when the root, opened file, folders, language or file operations change
        <--- {update}: root.rootPath[]; root.expandedDirs[]; config.language[]; root.revision[]

        var entries: seq[TreeEntry]
        try:
          visibleEntries(root.rootPath[], "", 0, root.expandedDirs[], entries)
        except CatchableError:
          discard

        for entryI, entry in entries:
          var entry = entry
          let entryPath = entry.path.absolutePath
          let indent = entry.depth.float32 * treeIndentStep

          - MouseArea.new:
            # rows are stacked vertically by the Layout, the indent of the
            # row content is set on the icons and the text below
            this.fillHorizontal(root)
            h = treeRowHeight
            cursor = pointingHand

            - UiRect.new:
              this.fill(parent)
              color = binding:
                if root.currentFile[].absolutePath == entryPath:
                  if parent.pressed[]: color_bg_accent_button_pressed[]
                  elif parent.hovered[]: color_bg_accent_button_hovered[]
                  else: color_bg_accent_button[]
                else:
                  if parent.pressed[]: color_bg_button_pressed[]
                  elif parent.hovered[]: color_bg_button_hovered[]
                  else: color_bg_button[]

              addTransition this.color

            if entry.isDir:
              - UiSvgImage.new:
                x = 4 + indent
                centerY = parent.center
                w = treeIconSize
                h = treeIconSize
                image = (if entry.expanded: "arrow-down".icon.svg else: "arrow-right".icon.svg)
                color = binding: colorTheme[].fgMuted

            - UiSvgImage.new:
              x = treeChevronSpace + indent
              centerY = parent.center
              w = treeIconSize
              h = treeIconSize
              image = (if entry.isDir: "folder".icon.svg else: "file".icon.svg)
              color = (if entry.isDir: folderIconColor(entry.path, false) else: fileIconColor(entry.path, false))

            - UiText.new:
              x = treeChevronSpace + treeIconSize + 6 + indent
              centerY = parent.center
              text = entry.name
              font = font_default.withSize(treeFontSize)
              color = binding:
                if root.currentFile[].absolutePath == entryPath: color_fg_accent[]
                elif parent.pressed[] or parent.hovered[]: color_fg_active[]
                else: color_fg[]

              addTransition this.color

            on this.clicked:
              if entry.isDir:
                var dirs = root.expandedDirs[]
                if entry.expanded:
                  let i = dirs.find(entry.relPath)
                  if i != -1: dirs.delete(i)
                else:
                  dirs.add entry.relPath
                root.expandedDirs[] = dirs
              else:
                root.fileOpener[].open(Location(path: entry.path.absolutePath))

            # right-click opens the file operations context menu; the right
            # button is not in acceptedButtons, so it doesn't affect the
            # pressed/clicked state of the row, but the event still reaches
            # this area through mouseButton while it is hovered
            on this.mouseButton:
              if e.button == MouseButton.right and e.pressed:
                let entryPathAbs = entry.path.absolutePath
                var entries: seq[MenuEntry]

                if entry.isDir:
                  entries.add MenuEntry(
                    text: locale[].tr"New folder",
                    action: proc() =
                      root.openNameDialog(ndkNewDir, entryPathAbs, locale[].tr"New folder", ""))
                  entries.add MenuEntry(
                    text: locale[].tr"New file",
                    action: proc() =
                      root.openNameDialog(ndkNewFile, entryPathAbs, locale[].tr"New file", ""))
                  entries.add menuSeparator()

                entries.add MenuEntry(
                  text: locale[].tr"Cut",
                  action: proc() = fileops.cut(entryPathAbs))
                entries.add MenuEntry(
                  text: locale[].tr"Copy",
                  action: proc() = fileops.copy(entryPathAbs))

                if entry.isDir:
                  entries.add MenuEntry(
                    text: locale[].tr"Paste",
                    disabled: proc(): bool =
                      # nothing to paste, or a cut entry pasted into its own
                      # directory would be a no-op
                      fileops.clipboard.path.len == 0 or
                      (fileops.clipboard.isCut and
                       fileops.clipboard.path.parentDir == entryPathAbs),
                    action: proc() =
                      if fileops.paste(entryPathAbs):
                        root.revision[] = root.revision[] + 1)
                entries.add menuSeparator()

                entries.add MenuEntry(
                  text: locale[].tr"Rename",
                  action: proc() =
                    root.openNameDialog(ndkRename, entryPathAbs, locale[].tr"Rename", entry.name))
                entries.add MenuEntry(
                  text: locale[].tr"Delete",
                  action: proc() =
                    root.deleteTarget = entryPathAbs
                    root.deleteConfirmText[] = locale[].tr"Delete" & " " & entry.name & "?"
                    root.deleteDialog.opened[] = true)

                root.contextMenu.openAtMouse(entries)

        # the rebuild replaces every row with new MouseAreas that haven't seen
        # any real mouse move event yet, so a row doesn't know the cursor is
        # over it and silently swallows the click that rebuilt the tree (e.g.
        # the second click on a folder at the same position); re-dispatch the
        # current mouse position to update hover states of the fresh tree
        let win = root.parentUiWindow
        if win != nil:
          win.syncScale()
          let mouseMove = new MouseMoveEvent
          mouseMove[] = MouseMoveEvent(window: win.siwinWindow, pos: win.mouseState.pos,
            kind: MouseMoveKind.move)
          win.recieve(WindowEvent(sender: win, event: mouseMove))

    # the context menu is a sibling of the scroll area (not of the rows), so
    # it is not clipped by the scroll area and survives row rebuilds
    - ContextMenu.new as this.contextMenu:
      discard

    # the dialogs are pinned to the top layer, so they cover the whole window
    # including the editor pane (the file tree is added before the editor)
    - ModalOverlay.new as this.nameDialog:
      layer = after root.root

      + this.content:
        w = 320
        h = 160

      - Panel.new:
        this.fill(parent)
        header = binding: root.nameDialogTitle[]

        - Layout(col(), align = center, gap = 10):
          this.centerIn(parent)

          - LineEdit.new as root.nameEdit:
            w = 260

            # enter confirms the name, escape closes the dialog (handled by
            # the modal overlay itself)
            this.textArea.keyDown.connectTo root, event:
              if event.key == Key.enter:
                root.confirmNameDialog()

          - Layout.row(gap = 10):
            - Button.new:
              text = binding: locale[].tr"Cancel"
              on this.activated:
                root.nameDialog.opened[] = false

            - Button.new:
              text = binding: locale[].tr"OK"
              on this.activated:
                root.confirmNameDialog()

    - ModalOverlay.new as this.deleteDialog:
      layer = after root.root

      + this.content:
        w = 320
        h = 150

      - Panel.new:
        this.fill(parent)
        header = binding: locale[].tr"Delete"

        - Layout(col(), align = center, gap = 10):
          this.centerIn(parent)

          - Label.new:
            text = binding: root.deleteConfirmText[]

          - Layout.row(gap = 10):
            - Button.new:
              text = binding: locale[].tr"Cancel"
              on this.activated:
                root.deleteDialog.opened[] = false

            - Button.new:
              text = binding: locale[].tr"Delete"
              accent = true
              on this.activated:
                root.deleteDialog.opened[] = false
                if fileops.delete(root.deleteTarget):
                  root.revision[] = root.revision[] + 1
