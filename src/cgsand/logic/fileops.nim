## file system operations for the file tree: cut/copy clipboard with paste,
## rename, delete, creating files and folders.
## rename/delete/createFile/createDir return an error message instead of
## raising: "" means success, anything else is why the operation failed
## (invalid name, name taken, file system error), so the caller can show it
## to the user. clipboard operations (cut/copy/paste) still return bool.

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
  ## a single path segment that can be created on Windows and everywhere else
  if name.len == 0 or name == "." or name == "..": return false
  if name[^1] in {' ', '.'}: return false
  for c in name:
    if c in {'<', '>', ':', '"', '/', '\\', '|', '?', '*'}: return false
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


proc rename*(path, newName: string): string =
  ## renames the entry at `path` to `newName` within its directory;
  ## returns "" on success, or an error message when the name is invalid,
  ## already taken there, or the file system operation fails
  if not isValidName(newName): return "Invalid name"
  let target = path.parentDir / newName
  if target == path: return ""
  if fileExists(target) or dirExists(target): return "Name already taken"
  try:
    moveEntry(path, target)
    return ""
  except CatchableError as exc:
    return exc.msg


proc delete*(path: string): string =
  ## deletes a file or a folder with all its content; returns "" on success,
  ## or an error message when the entry doesn't exist or the removal fails
  if not dirExists(path) and not fileExists(path): return "Entry not found"
  try:
    if dirExists(path): removeDir(path)
    else: removeFile(path)
    return ""
  except CatchableError as exc:
    return exc.msg


proc createFile*(dir, name: string): string =
  ## creates an empty file `dir/name`; returns "" on success, or an error
  ## message when the name is invalid, already taken, or writing fails
  if not isValidName(name): return "Invalid name"
  let target = dir / name
  if fileExists(target) or dirExists(target): return "Name already taken"
  try:
    writeFile(target, "")
    return ""
  except CatchableError as exc:
    return exc.msg


proc createDir*(dir, name: string): string =
  ## creates a folder `dir/name`; returns "" on success, or an error
  ## message when the name is invalid, already taken, or creation fails
  if not isValidName(name): return "Invalid name"
  let target = dir / name
  if fileExists(target) or dirExists(target): return "Name already taken"
  try:
    createDir(target)
    return ""
  except CatchableError as exc:
    return exc.msg