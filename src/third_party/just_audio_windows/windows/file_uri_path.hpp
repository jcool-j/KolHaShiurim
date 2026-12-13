#pragma once

#include <stdexcept>
#include <string>
#include <string_view>

namespace just_audio_windows {

inline int HexDigit(char c) {
  if ('0' <= c && c <= '9') return c - '0';
  if ('a' <= c && c <= 'f') return c - 'a' + 10;
  if ('A' <= c && c <= 'F') return c - 'A' + 10;
  return -1;
}

// Convert a Dart Uri.file() value to a UTF-8 Win32 path. Decode path
// components once, never as form data and never as a second URI. Encoded
// separators must not become structural path components.
inline std::string FileUriToUtf8Path(std::string_view uri) {
  if (uri.substr(0, 7) != "file://") {
    throw std::invalid_argument("Expected an absolute file URI");
  }
  uri.remove_prefix(7);
  const auto slash = uri.find('/');
  if (slash == std::string_view::npos) {
    throw std::invalid_argument("Expected an absolute file path");
  }
  const bool unc = slash != 0;
  if (!unc) {
    if (uri.size() < 5 || uri[2] != ':' || uri[3] != '/' ||
        !((uri[1] >= 'A' && uri[1] <= 'Z') ||
          (uri[1] >= 'a' && uri[1] <= 'z'))) {
      throw std::invalid_argument("Expected an absolute drive path");
    }
    uri.remove_prefix(1);
  } else if (slash + 1 >= uri.size() || uri[slash + 1] == '/') {
    throw std::invalid_argument("Expected a UNC share path");
  }
  std::string path = unc ? "\\\\" : "";
  for (size_t i = 0; i < uri.size(); ++i) {
    char c = uri[i];
    if (c == '/') {
      path += '\\';
      continue;
    }
    if (c == '?' || c == '#') {
      throw std::invalid_argument("Unexpected query or fragment in file URI");
    }
    if (c == '%') {
      if (i + 2 >= uri.size()) {
        throw std::invalid_argument("Incomplete escape in file URI");
      }
      const auto hi = HexDigit(uri[i + 1]);
      const auto lo = HexDigit(uri[i + 2]);
      if (hi < 0 || lo < 0) {
        throw std::invalid_argument("Invalid escape in file URI");
      }
      c = static_cast<char>(hi * 16 + lo);
      i += 2;
    }
    if (c == '/' || c == '\\' || c == '\0' ||
        (c == ':' && (unc || i != 1))) {
      throw std::invalid_argument("Invalid character in file path");
    }
    path += c;
  }
  return path;
}

}  // namespace just_audio_windows
