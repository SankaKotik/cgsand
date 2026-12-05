## file system operations for the file tree: cut/copy clipboard with paste,
## rename, delete, creating files and folders.
## operations return false on failure (invalid name, name taken, file system
## error) instead of raising, so the caller can decide how to report it.

import std/[os, strutils]


type
  FileClipboard* = object
    ## the tree's internal clipboard: one entry, either cut or copied
    path*: string
      ## full path of the cut/copied entry, "" = clipboard is empty
    isCut*: bool


var clipboard*: FileClipboard
  ## the single file tree clipboard, shared by all trees


proc clearClipboard*() =
  clipboard.path = ""
  clipboard.isCut = false


proc cut*(path: string) =
  ## mark an entry to be moved on the next paste
  clipboard.path = path
  clipboard.isCut = true


proc copy*(path: string) =
  ## mark an entry to be copied on the next paste
  clipboard.path = path
  clipboard.isCut = false


proc uniquePath*(dir, name: string): string =
  ## `dir / name` when it is free, otherwise "name copy", "name copy 2", ...
  result = dir / name
  var n = 1
  while fileExists(result) or dirExists(result):
    result = dir / (name & " copy" & (if n > 1: $n else: ""))
    inc n


proc isValidName*(name: string): bool =
  if name.len == 0 or name == "." or name == "..": return false
  for c in name:
    if c in {'/', '\0'}: return false
  true


proc moveEntry*(src, dest: string) =
  ## moves a file or a folder to `dest` (std/os has moveFile and moveDir but
  ## no common movePath)
  if dirExists(src): moveDir(src, dest)
  else: moveFile(src, dest)


proc paste*(destDir: string): bool =
  ## pastes the clipboard entry into `destDir`: moves it when cut, copies it
  ## when copied. a cut entry cannot be pasted into its own directory, and a
  ## directory cannot be pasted into itself
  if clipboard.path.len == 0: return false
  let (srcDir, name) = clipboard.path.splitPath
  if clipboard.isCut and srcDir.absolutePath == destDir.absolutePath: return false

  let target = uniquePath(destDir, name)
  if dirExists(clipboard.path) and
      target.absolutePath.startsWith(clipboard.path.absolutePath / ""):
    return false

  try:
    if clipboard.isCut:
      moveEntry(clipboard.path, target)
      clearClipboard()
    elif dirExists(clipboard.path):
      copyDir(clipboard.path, target)
    else:
      copyFile(clipboard.path, target)
    return true
  except CatchableError:
    return false


proc rename*(path, newName: string): bool =
  ## renames the entry at `path` to `newName` within its directory;
  ## fails when the name is invalid or already taken there
  if not isValidName(newName): return false
  let target = path.parentDir / newName
  if target == path: return true
  if fileExists(target) or dirExists(target): return false
  try:
    moveEntry(path, target)
    return true
  except CatchableError:
    return false


proc delete*(path: string): bool =
  ## deletes a file or a folder with all its content
  if not dirExists(path) and not fileExists(path): return false
  try:
    if dirExists(path): removeDir(path)
    else: removeFile(path)
    return true
  except CatchableError:
    return false


proc createFile*(dir, name: string): bool =
  ## creates an empty file `dir/name`; fails when the name is invalid or taken
  if not isValidName(name): return false
  let target = dir / name
  if fileExists(target) or dirExists(target): return false
  try:
    writeFile(target, "")
    return true
  except CatchableError:
    return false


proc createDir*(dir, name: string): bool =
  ## creates a folder `dir/name`; fails when the name is invalid or taken
  if not isValidName(name): return false
  let target = dir / name
  if fileExists(target) or dirExists(target): return false
  try:
    createDir(target)
    return true
  except CatchableError:
    return false