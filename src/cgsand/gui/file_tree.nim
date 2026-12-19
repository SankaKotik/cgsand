## file tree panel like in VSCode: shows the directory tree of the workspace
## root, folders are expanded/collapsed by click, files are opened by click,
## right-click opens the file operations menu (create, cut, copy, rename,
## delete, paste)

import std/[os, algorithm, strutils]
import pkg/sigui/[uibase, events, mouseArea, scrollArea, layouts, animations, windowCreation]
import pkg/toscel/[fonts, icons, transitions, colors, label, contextMenu, menuBar,
                   modalOverlay, lineEdit, button, focus]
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

  PromptKind* = enum
    ## what the file operations dialog (shared by new file, new folder,
    ## rename and delete) asks for
    pkNewFile
    pkNewFolder
    pkRename
    pkDelete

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

    # the file operations dialog (new file / new folder / rename / delete)
    promptKind: PromptKind
    promptTarget: string
      ## for new file/folder: the directory to create the entry in;
      ## for rename/delete: the path of the entry
    promptOpened: Property[bool] = false.property
    promptTitle: Property[string] = "".property
    promptPlaceholder: Property[string] = "".property
    promptMessage: Property[string] = "".property
      ## the question shown by the delete dialog, entry name included
    promptConfirmText: Property[string] = "".property
    promptName: Property[string] = "".property
      ## the line edit's text, kept in sync while typing
    promptError: Property[string] = "".property
      ## validation or file system error, shown under the input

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


proc openPrompt(this: FileTree, kind: PromptKind, target: string, initialName = "", isDir = false) =
  ## opens the file operations dialog for new file / new folder / rename /
  ## delete; `target` is the directory to create in, or the entry's path
  this.promptKind = kind
  this.promptTarget = target
  this.promptName[] = initialName
  this.promptError[] = ""

  case kind
  of pkNewFile:
    this.promptTitle[] = locale[].tr"New file"
    this.promptPlaceholder[] = locale[].tr"File name"
    this.promptConfirmText[] = locale[].tr"Create"
  of pkNewFolder:
    this.promptTitle[] = locale[].tr"New folder"
    this.promptPlaceholder[] = locale[].tr"Folder name"
    this.promptConfirmText[] = locale[].tr"Create"
  of pkRename:
    this.promptTitle[] = locale[].tr"Rename"
    this.promptConfirmText[] = locale[].tr"Rename"
  of pkDelete:
    this.promptTitle[] = if isDir: locale[].tr"Delete folder" else: locale[].tr"Delete file"
    this.promptMessage[] = (if isDir: locale[].tr"Delete this folder?"
                            else: locale[].tr"Delete this file?") & " " & target.splitPath.tail
    this.promptConfirmText[] = locale[].tr"Delete"

  this.promptOpened[] = true


proc confirmPrompt(this: FileTree) =
  ## applies the dialog: creates, renames or deletes the entry; closes it and
  ## rebuilds the tree on success, shows the error message on failure
  if not this.promptOpened[]: return

  if this.promptKind == pkDelete:
    let err = fileops.delete(this.promptTarget)
    if err.len > 0:
      this.promptError[] = err
      return
    this.promptOpened[] = false
    this.revision[] = this.revision[] + 1
    return

  let name = this.promptName[].strip

  # the checks below mirror fileops', so the dialog can show a translated
  # message instead of the raw error; the operation repeats them itself
  if not fileops.isValidName(name):
    this.promptError[] = (if this.promptKind == pkNewFile: locale[].tr"Enter a file name"
                          elif this.promptKind == pkNewFolder: locale[].tr"Enter a folder name"
                          else: locale[].tr"Enter a new name")
    return

  let target = (if this.promptKind == pkRename: this.promptTarget.parentDir / name
                else: this.promptTarget / name)
  # renaming to the current name is not an error
  if (fileExists(target) or dirExists(target)) and
      not (this.promptKind == pkRename and target == this.promptTarget):
    this.promptError[] = (if this.promptKind == pkNewFolder: locale[].tr"A folder with this name already exists"
                          elif this.promptKind == pkRename: locale[].tr"An item with this name already exists"
                          else: locale[].tr"A file with this name already exists")
    return

  let err = (if this.promptKind == pkNewFile: fileops.createFile(this.promptTarget, name)
              elif this.promptKind == pkNewFolder: fileops.createDir(this.promptTarget, name)
              else: fileops.rename(this.promptTarget, name))
  if err.len > 0:
    this.promptError[] = err
    return

  this.promptOpened[] = false
  this.revision[] = this.revision[] + 1


proc promptNewFile*(this: FileTree) =
  ## opens the new-file dialog (Ctrl+Shift+N, "File - New file"); the file is
  ## created in the folder of the currently opened file when that folder is
  ## inside the tree root, otherwise in the tree root itself
  if this.promptOpened[]: return
  var dir = this.rootPath[]
  let current = this.currentFile[]
  if current.len > 0:
    let parent = current.parentDir
    if parent.len > 0 and dirExists(parent):
      let rel = parent.absolutePath.relativePath(this.rootPath[].absolutePath)
      if rel == "." or (not rel.startsWith("..") and not isAbsolute(rel)):
        dir = parent
  this.openPrompt(pkNewFile, dir)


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
                    action: proc() = root.openPrompt(pkNewFolder, entryPathAbs))
                  entries.add MenuEntry(
                    text: locale[].tr"New file",
                    action: proc() = root.openPrompt(pkNewFile, entryPathAbs))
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
                  action: proc() = root.openPrompt(pkRename, entryPathAbs, entry.name))
                entries.add MenuEntry(
                  text: locale[].tr"Delete",
                  action: proc() = root.openPrompt(pkDelete, entryPathAbs, isDir = entry.isDir))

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

    # the dialog is pinned to the top layer, so it covers the whole window
    # including the editor pane (the file tree is added before the editor)
    - ModalOverlay.new:
      layer = after root.root
      opened = binding: root.promptOpened[]

      # closing via escape or a click outside of the content does not go
      # through the flag, so sync it back
      on this.opened.changed:
        if not this.opened[]:
          root.promptOpened[] = false

      # enter confirms the dialog, the same way the button does
      on this.gotSignal:
        if root.promptOpened[] and
            e of WindowEvent and e.WindowEvent.event of KeyEvent:
          let keyEvent = (ref KeyEvent)(e.WindowEvent.event)
          if keyEvent.pressed and keyEvent.key == Key.enter:
            e.WindowEvent.handled = true
            root.confirmPrompt()

      + this.content:
        w = 440
        h = 176

      --- Uiobj.new:  # recreated on open and on language change
        <--- {update}: root.promptOpened[]; config.language[]

        # the guard also keeps setFocus from stealing focus while closed
        if root.promptOpened[]:
          this.fill(parent.content)

          - UiRect.new:
            this.fill(parent)
            radius = 8
            color = binding: colorTheme[].bgOverlay

          - UiRectBorder.new:
            layer = after parent
            this.fill(parent)
            radius = 8
            borderWidth = 1
            color = binding: colorTheme[].borderOverlay

          - Label.new:  # title
            left = parent.left + 16
            centerY = parent.top + 28
            text = binding: root.promptTitle[]
            fontSize = 16
            color = binding: colorTheme[].sText

          if root.promptKind != pkDelete:
            - LineEdit.new:
              left = parent.left + 16
              right = parent.right - 16
              top = parent.top + 52
              placeholder = binding: root.promptPlaceholder[]
              text = root.promptName[]
              root.promptName[] = binding: this.text[]
              valid = binding: root.promptError[].len == 0

              on this.textArea.textEdited:
                root.promptError[] = ""

              setFocus this
          else:
            - Label.new:  # the question, with the entry name
              left = parent.left + 16
              right = parent.right - 16
              top = parent.top + 58
              text = binding: root.promptMessage[]
              fontSize = 14
              color = binding: colorTheme[].sText

          - Label.new:  # error, empty when there is none
            left = parent.left + 16
            right = parent.right - 16
            top = parent.top + 96
            text = binding: root.promptError[]
            fontSize = 13
            color = binding: colorTheme[].sError

          - Button.new as confirmButton:
            right = parent.right - 16
            bottom = parent.bottom - 16
            text = binding: root.promptConfirmText[]
            accent = true

            on this.activated:
              root.confirmPrompt()

          - Button.new:
            right = confirmButton.left - 8
            bottom = parent.bottom - 16
            text = binding: locale[].tr"Cancel"

            on this.activated:
              root.promptOpened[] = false
