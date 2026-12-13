#include "../file_uri_path.hpp"

#include <cassert>

int main() {
  using just_audio_windows::FileUriToUtf8Path;
  assert(FileUriToUtf8Path("file:///C:/Music/%D7%A9%20+%23%2523.MP3") ==
         "C:\\Music\\\xd7\xa9 +#%23.MP3");
  assert(FileUriToUtf8Path("file://nas/share/lessons/lesson.wav") ==
         "\\\\nas\\share\\lessons\\lesson.wav");
  for (const auto uri : {"file:relative.mp3", "file:///C:/bad%00.mp3",
                        "file:///C:/bad%2Fname.mp3", "file:///C:/bad%5Cname.mp3",
                        "file:///C:/bad%2Z.mp3", "file:///C:/bad%.mp3",
                        "file:///C:/lesson.mp3?query", "file:///C:/lesson.mp3#part"}) {
    bool rejected = false;
    try {
      FileUriToUtf8Path(uri);
    } catch (const std::invalid_argument&) {
      rejected = true;
    }
    assert(rejected);
  }
}
