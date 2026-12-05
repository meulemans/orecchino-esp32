// In-memory file and directory operations needed by the tile store test.
// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <stddef.h>
#include <stdint.h>
#include <map>
#include <set>
#include <string>
#include <utility>

struct MockTileFS;
class File {
  MockTileFS* fs = nullptr;
  std::string file_path;
  bool directory = false;
  size_t child = 0;

public:
  File() = default;
  File(MockTileFS* owner, const std::string& path, bool dir = false)
      : fs(owner), file_path(path), directory(dir) {}

  explicit operator bool() const { return fs != nullptr; }
  bool isDirectory() const { return directory; }
  const char* path() const { return file_path.c_str(); }
  const char* name() const { return file_path.c_str() + file_path.rfind('/') + 1; }
  size_t readBytes(char*, size_t) { return 0; }   // .src handling is outside the upload test
  size_t print(const char*) { return 0; }
  void close() { fs = nullptr; }
  File openNextFile();
  size_t size() const;
  size_t write(const uint8_t* bytes, size_t count);
};

struct MockTileFS {
  std::map<std::string, std::string> files;
  std::set<std::string> dirs;
  size_t capacity = 1048576;
  bool fail_rename = false;
  bool short_write = false;

  bool begin(bool, const char*, int, const char*) { return true; }
  bool exists(const char* path) const { return files.count(path) || dirs.count(path); }
  bool mkdir(const char* path) { return dirs.insert(path).second; }
  bool rmdir(const char* path) { return dirs.erase(path) != 0; }
  bool remove(const char* path) { return files.erase(path) != 0; }
  size_t totalBytes() const { return capacity; }
  size_t usedBytes() const {
    size_t result = 0;
    for (const auto& file : files) result += file.second.size();
    return result;
  }

  File open(const char* path, const char* mode = "r") {
    if (*mode == 'w') files[path].clear();
    if (files.count(path)) return File(this, path);
    if (dirs.count(path)) return File(this, path, true);
    return File();
  }

  bool rename(const char* source, const char* target) {
    auto from = files.find(source);
    if (fail_rename || from == files.end()) return false;
    files[target] = std::move(from->second);
    files.erase(from);
    return true;
  }
};

inline File File::openNextFile() {
  const std::string prefix = file_path + '/';
  auto is_child = [&](const std::string& path) {
    return path.compare(0, prefix.size(), prefix) == 0 &&
           path.find('/', prefix.size()) == std::string::npos;
  };
  size_t index = 0;
  for (const auto& dir : fs->dirs)
    if (is_child(dir) && index++ == child) { child++; return File(fs, dir, true); }
  for (const auto& file : fs->files)
    if (is_child(file.first) && index++ == child) { child++; return File(fs, file.first); }
  return File();
}

inline size_t File::size() const { return fs->files.at(file_path).size(); }

inline size_t File::write(const uint8_t* bytes, size_t count) {
  if (fs->short_write && count != 0) count--;
  fs->files.at(file_path).append(reinterpret_cast<const char*>(bytes), count);
  return count;
}

extern MockTileFS LittleFS;
