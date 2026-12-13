#pragma comment(lib, "windowsapp")

#include <exception>
#include <functional>
#include <chrono>
#include <optional>
#include <mutex>
#include <memory>

// This must be included before many other Windows headers.
#include <windows.h>
#include <shcore.h>

#include <flutter/event_channel.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Media.Audio.h>
#include <winrt/Windows.Media.Core.h>
#include <winrt/Windows.Media.Playback.h>
#include <winrt/Windows.System.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.Storage.Streams.h>
#include "file_uri_path.hpp"
#include "url_code.hpp"

#define TO_MILLISECONDS(timespan) timespan.count() / 10000
#define TO_MICROSECONDS(timespan) TO_MILLISECONDS(timespan) * 1000

using flutter::EncodableMap;
using flutter::EncodableValue;

using namespace winrt::Windows::Foundation;
using namespace winrt::Windows::Media;

using winrt::Windows::Media::Core::MediaSource;

// Looks for |key| in |map|, returning the associated value if it is present, or
// a nullptr if not.
//
// The variant types are mapped with Dart types in following ways:
// std::monostate       -> null
// bool                 -> bool
// int32_t              -> int
// int64_t              -> int
// double               -> double
// std::string          -> String
// std::vector<uint8_t> -> Uint8List
// std::vector<int32_t> -> Int32List
// std::vector<int64_t> -> Int64List
// std::vector<float>   -> Float32List
// std::vector<double>  -> Float64List
// EncodableList        -> List
// EncodableMap         -> Map
const EncodableValue* ValueOrNull(const EncodableMap& map, const char* key) {
  auto it = map.find(EncodableValue(key));
  if (it == map.end()) {
    return nullptr;
  }
  return &(it->second);
}

// Converts a std::string to std::wstring
auto TO_WIDESTRING = [](std::string string) -> std::wstring {
  if (string.empty()) {
    return std::wstring();
  }
  int32_t target_length =
    ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, string.data(),
      static_cast<int32_t>(string.length()), nullptr, 0);
  if (target_length == 0) {
    return std::wstring();
  }
  std::wstring utf16_string;
  utf16_string.resize(target_length);
  int32_t converted_length =
    ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, string.data(),
      static_cast<int32_t>(string.length()),
      utf16_string.data(), target_length);
  if (converted_length == 0) {
    return std::wstring();
  }
  return utf16_string;
};

// Runs a task on Flutter's platform thread (the thread owning the engine's
// BinaryMessenger). This is required for platform channel sends on Windows.
using PlatformTaskRunner = std::function<void(std::function<void()>)>;

struct JustAudioSinkState {
  std::mutex mutex;
  std::unique_ptr<flutter::EventSink<>> sink;
  std::optional<flutter::EncodableValue> last_event;
};

class JustAudioEventSink {
public:
  // Prevent copying.
  JustAudioEventSink(JustAudioEventSink const&) = delete;
  JustAudioEventSink& operator=(JustAudioEventSink const&) = delete;

  JustAudioEventSink::JustAudioEventSink(
    flutter::BinaryMessenger* messenger,
    const std::string& id,
    PlatformTaskRunner run_on_platform_thread) :
    run_on_platform_thread_(std::move(run_on_platform_thread)),
    state_(std::make_shared<JustAudioSinkState>()) {
    auto event_channel =
      std::make_unique<flutter::EventChannel<flutter::EncodableValue>>(messenger, id, &flutter::StandardMethodCodec::GetInstance());

    auto state = state_;
    auto event_handler = std::make_unique<flutter::StreamHandlerFunctions<>>(
      [state](const EncodableValue* arguments, std::unique_ptr<flutter::EventSink<>>&& events) -> std::unique_ptr<flutter::StreamHandlerError<>> {
        std::lock_guard<std::mutex> lock(state->mutex);
        state->sink = std::move(events);
        // If an event arrived before the stream was listened to, send the most
        // recent cached event immediately.
        if (state->sink && state->last_event) {
          state->sink->Success(*state->last_event);
        }
        return nullptr;
      }, [state](const EncodableValue* arguments) -> std::unique_ptr<flutter::StreamHandlerError<>> {
        std::lock_guard<std::mutex> lock(state->mutex);
        state->sink.reset();
        return nullptr;
      });

    event_channel->SetStreamHandler(std::move(event_handler));
  }

  void Success(const EncodableValue& event) {
    auto state = state_;
    auto event_copy = event;
    if (run_on_platform_thread_) {
      run_on_platform_thread_([state, event_copy]() mutable {
        std::lock_guard<std::mutex> lock(state->mutex);
        state->last_event = event_copy;
        if (state->sink) {
          state->sink->Success(event_copy);
        }
      });
      return;
    }

    std::lock_guard<std::mutex> lock(state->mutex);
    state->last_event = event_copy;
    if (state->sink) {
      state->sink->Success(event_copy);
    }
  }

private:
  PlatformTaskRunner run_on_platform_thread_;
  std::shared_ptr<JustAudioSinkState> state_;
};

class AudioPlayer {
private:
  /* data */
public:
  std::string id;
  Playback::MediaPlayer mediaPlayer{};
  Playback::MediaPlaybackList mediaPlaybackList{};

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> player_channel_;
  std::unique_ptr<JustAudioEventSink> event_sink_ = nullptr;
  std::unique_ptr<JustAudioEventSink> data_sink_ = nullptr;

  winrt::event_token playback_state_changed_token_{};
  winrt::event_token seek_completed_token_{};
  winrt::event_token media_failed_token_{};
  winrt::event_token media_opened_token_{};
  winrt::event_token current_item_changed_token_{};
  winrt::event_token item_failed_token_{};

  PlatformTaskRunner run_on_platform_thread_;

  AudioPlayer::AudioPlayer(
    std::string idx,
    flutter::BinaryMessenger* messenger,
    PlatformTaskRunner run_on_platform_thread) :
    run_on_platform_thread_(std::move(run_on_platform_thread)) {
    id = idx;

    // Set up channels
    player_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
        messenger, "com.ryanheise.just_audio.methods." + idx,
        &flutter::StandardMethodCodec::GetInstance()
        );

    player_channel_->SetMethodCallHandler(
      [player = this](const auto& call, auto result) {
      player->HandleMethodCall(call, std::move(result));
    });

    event_sink_ = std::make_unique<JustAudioEventSink>(
      messenger, "com.ryanheise.just_audio.events." + idx, run_on_platform_thread_);
    data_sink_ = std::make_unique<JustAudioEventSink>(
      messenger, "com.ryanheise.just_audio.data." + idx, run_on_platform_thread_);

    /// Set up event callbacks
    // Playback event
    playback_state_changed_token_ = mediaPlayer.PlaybackSession().PlaybackStateChanged([=](auto, const auto& args) -> void {
      broadcastState();
    });

    // The actual position may update after setting it, particularly paused.
    seek_completed_token_ = mediaPlayer.PlaybackSession().SeekCompleted([=](auto, const auto& args) -> void {
      broadcastState();
    });

    // Player error event
    media_failed_token_ = mediaPlayer.MediaFailed([=](auto, const Playback::MediaPlayerFailedEventArgs& args) -> void {
      std::string errorMessage = winrt::to_string(args.ErrorMessage());

      std::cerr << "[just_audio_windows] Media error: " << errorMessage << std::endl;

      broadcastFailure(args.ExtendedErrorCode().value, "MediaFailed: " + errorMessage);
    });

    // Fires when the media source has been opened. This is important because
    // PlaybackStateChanged is not guaranteed to transition out of Opening until
    // playback starts on all systems.
    media_opened_token_ = mediaPlayer.MediaOpened([=](auto, const auto& args) -> void {
      broadcastState();
    });

    mediaPlaybackList.MaxPlayedItemsToKeepOpen(2);
    current_item_changed_token_ = mediaPlaybackList.CurrentItemChanged([=](auto, const auto& args) -> void {
      broadcastState();
    });
    item_failed_token_ = mediaPlaybackList.ItemFailed([=](auto, const Playback::MediaPlaybackItemFailedEventArgs& args) -> void {
      auto error = winrt::hresult_error(args.Error().ExtendedError());

      auto message = winrt::to_string(error.message());

      std::cerr << "[just_audio_windows] Item error: " << message << std::endl;

      broadcastFailure(args.Error().ExtendedError().value, "ItemFailed: " + message);
    });
  }
  AudioPlayer::~AudioPlayer() {
    player_channel_->SetMethodCallHandler(nullptr);

    // Unsubscribe from WinRT callbacks first to avoid firing into a destroyed
    // player instance after Close().
    try {
      mediaPlayer.PlaybackSession().PlaybackStateChanged(
        playback_state_changed_token_);
    } catch (...) {
    }
    try {
      mediaPlayer.PlaybackSession().SeekCompleted(seek_completed_token_);
    } catch (...) {
    }
    try {
      mediaPlayer.MediaFailed(media_failed_token_);
    } catch (...) {
    }
    try {
      mediaPlayer.MediaOpened(media_opened_token_);
    } catch (...) {
    }
    try {
      mediaPlaybackList.CurrentItemChanged(current_item_changed_token_);
    } catch (...) {
    }
    try {
      mediaPlaybackList.ItemFailed(item_failed_token_);
    } catch (...) {
    }

    mediaPlayer.Close();
  }

  bool HasPlayerId(std::string playerId) {
    return id == playerId;
  }

  void AudioPlayer::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result
  ) {
    const auto* args = method_call.arguments() == nullptr ? nullptr :
        std::get_if<flutter::EncodableMap>(method_call.arguments());

    std::cerr << "[just_audio_windows] Called " << method_call.method_name() << std::endl;

    // WinRT can fail synchronously (for example if the read-only file stream
    // cannot open). Return the numeric HRESULT expected by just_audio.
    try {
      HandleCommand(method_call, args, result.get());
    } catch (winrt::hresult_error const& error) {
      result->Error(std::to_string(error.code().value), winrt::to_string(error.message()));
    } catch (std::exception const& error) {
      result->Error("command_error", error.what());
    }
  }

  void HandleCommand(const flutter::MethodCall<flutter::EncodableValue>& method_call,
      const flutter::EncodableMap* args,
      flutter::MethodResult<flutter::EncodableValue>* result) {
    const flutter::EncodableMap empty_args;
    if (args == nullptr) args = &empty_args;
    if (method_call.method_name().compare("load") == 0) {
      const auto* audioSourceData = std::get_if<flutter::EncodableMap>(ValueOrNull(*args, "audioSource"));
      const auto* initialPosition = std::get_if<int>(ValueOrNull(*args, "initialPosition"));
      const auto* initialIndex = std::get_if<int>(ValueOrNull(*args, "initialIndex"));

      if (!audioSourceData) return result->Error("load_error", "Missing audio source");
      loadSource(*audioSourceData);
      if (initialIndex != nullptr) {
        seekToItem((uint32_t)*initialIndex);
      }
      // Zero is the native default. Setting it while opening risks a seek
      // into an uninitialized decoder and serves no purpose.
      if (initialPosition != nullptr && *initialPosition != 0) {
        seekToPosition(*initialPosition);
      }

      // Ensure Dart receives at least one state update associated with this
      // load, even if platform callbacks arrive before the EventChannel starts
      // listening.
      broadcastState();
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("play") == 0) {
      mediaPlayer.Play();
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("pause") == 0) {
      mediaPlayer.Pause();
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("setVolume") == 0) {
      const auto* volume = std::get_if<double>(ValueOrNull(*args, "volume"));
      if (!volume) {
        return result->Error("volume_error", "volume argument missing");
      }
      float volumeFloat = (float)*volume;
      mediaPlayer.Volume(volumeFloat);
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("setSpeed") == 0) {
      const auto* speed = std::get_if<double>(ValueOrNull(*args, "speed"));
      if (!speed) {
        return result->Error("speed_error", "speed argument missing");
      }
      float speedFloat = (float)*speed;
      mediaPlayer.PlaybackRate(speedFloat);
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("setPitch") == 0) {
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("setSkipSilence") == 0) {
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("setLoopMode") == 0) {
      const auto* loopModePtr = std::get_if<int32_t>(ValueOrNull(*args, "loopMode"));
      if (loopModePtr == nullptr) {
        return result->Error("loopMode_error", "loopMode argument missing");
      }

      switch (*loopModePtr) {
      case 0: // off
        mediaPlayer.IsLoopingEnabled(false);
        mediaPlaybackList.AutoRepeatEnabled(false);
        break;
      case 1: // one
        mediaPlayer.IsLoopingEnabled(true);
        mediaPlaybackList.AutoRepeatEnabled(false);
        break;
      case 2: // all
        mediaPlayer.IsLoopingEnabled(false);
        mediaPlaybackList.AutoRepeatEnabled(true);
        break;
      default:
        return result->Error("loopMode_error", "loopMode is invalid");
      }

      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("setShuffleMode") == 0) {
      const auto* shuffleModePtr = std::get_if<int32_t>(ValueOrNull(*args, "shuffleMode"));
      if (shuffleModePtr == nullptr) {
        return result->Error("shuffleMode_error", "shuffleMode argument missing");
      }

      switch (*shuffleModePtr) {
      case 0: // none
        mediaPlaybackList.ShuffleEnabled(false);
        break;
      case 1: // all
        mediaPlaybackList.ShuffleEnabled(true);
        break;
      default:
        return result->Error("shuffleMode_error", "shuffleMode is invalid");
      }

      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("setShuffleOrder") == 0) {
      const auto* source = std::get_if<flutter::EncodableMap>(ValueOrNull(*args, "audioSource"));
      if (!source) return result->Error("argument_error", "Missing audio source");

      setShuffleOrder(*source);

      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("setAutomaticallyWaitsToMinimizeStalling") == 0) {
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("setCanUseNetworkResourcesForLiveStreamingWhilePaused") == 0) {
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("setPreferredPeakBitRate") == 0) {
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("seek") == 0) {
      const auto* index = std::get_if<int>(ValueOrNull(*args, "index"));
      if (index != nullptr) {
        seekToItem((uint32_t)*index);
      }

      const auto* position = ValueOrNull(*args, "position");

      if (position != nullptr) {
        seekToPosition((*position).LongValue());
      }
      
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("concatenatingInsertAll") == 0) {
      const auto* index = std::get_if<int>(ValueOrNull(*args, "index"));
      const auto* children = std::get_if<flutter::EncodableList>(ValueOrNull(*args, "children"));

      auto items = mediaPlaybackList.Items();

      int currentIndex = *index;
      for (auto& child : *children) {
        const auto* childMap = std::get_if<flutter::EncodableMap>(&child);
        auto mediaSource = createMediaPlaybackItem(*childMap);
        auto item = Playback::MediaPlaybackItem(mediaSource);

        items.InsertAt(currentIndex, item);
        currentIndex++;
      }

      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("concatenatingRemoveRange") == 0) {
      const auto* start = std::get_if<int>(ValueOrNull(*args, "startIndex"));
      const auto* end = std::get_if<int>(ValueOrNull(*args, "endIndex")); // Does not include this item

      int startIndex = *start;
      int endIndex = *end;

      auto items = mediaPlaybackList.Items();
      auto size = (int) items.Size();

      if (endIndex > startIndex && startIndex >= 0 && endIndex <= size) {
        int count = endIndex - startIndex;

        for (int i = 0; i < count; i++) {
          // The item to remove should always be located at `startIndex`.
          items.RemoveAt(startIndex);
        }
        return result->Success(flutter::EncodableMap());
      } else {
        return result->Error("concatenatingRemoveRange_error", "invalid range");
      }
    } else if (method_call.method_name().compare("concatenatingMove") == 0) {
      const auto* from = std::get_if<int>(ValueOrNull(*args, "currentIndex"));
      const auto* to = std::get_if<int>(ValueOrNull(*args, "newIndex"));

      auto items = mediaPlaybackList.Items();
      auto size = (int) items.Size();

      int currentIndex = *from;
      int newIndex = *to;

      auto item = items.GetAt(currentIndex);

      if (currentIndex >= size || newIndex > size) {
        return result->Error("concatenatingMove_error", "index out of bounds");
      }

      items.RemoveAt(currentIndex);
      items.InsertAt(newIndex, item);
      // Do nothing if the two equals
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("setAndroidAudioAttributes") == 0) {
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("audioEffectSetEnabled") == 0) {
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("androidLoudnessEnhancerSetTargetGain") == 0) {
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("androidEqualizerGetParameters") == 0) {
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("androidEqualizerBandSetGain") == 0) {
      result->Success(flutter::EncodableMap());
    } else if (method_call.method_name().compare("dispose") == 0) {
      mediaPlayer.Close();
      result->Success(flutter::EncodableMap());
    } else {
      result->NotImplemented();
    }
  }

  void AudioPlayer::loadSource(const flutter::EncodableMap& source) const& {
    auto items = mediaPlaybackList.Items();
    items.Clear(); // Always clear the list since we are resetting

    const std::string* type = std::get_if<std::string>(ValueOrNull(source, "type"));

    if (type->compare("concatenating") == 0) {
      const auto* children = std::get_if<flutter::EncodableList>(ValueOrNull(source, "children"));

      for (auto& child : *children) {
        const auto* childMap = std::get_if<flutter::EncodableMap>(&child);
        auto item = createMediaPlaybackItem(*childMap);
        items.Append(item);
      }

      mediaPlayer.Source(mediaPlaybackList.as<Playback::IMediaPlaybackSource>());
    } else {
      mediaPlayer.Source(createMediaPlaybackItem(source).as<Playback::IMediaPlaybackSource>());
    }
  }

  /**
  * Creates a single MediaPlaybackItem, which can be used directly or inside a list.
  */
  Playback::MediaPlaybackItem AudioPlayer::createMediaPlaybackItem(const flutter::EncodableMap& source) const& {
    const std::string* type = std::get_if<std::string>(ValueOrNull(source, "type"));

    if (type->compare("clipping") == 0) {
      const auto* child = std::get_if<flutter::EncodableMap>(ValueOrNull(source, "child"));
      auto childSource = createMediaSource(*child);

      const auto* startUs = std::get_if<int32_t>(ValueOrNull(*child, "start"));
      const auto* endUs = std::get_if<int32_t>(ValueOrNull(*child, "end"));

      auto start = 0; // Default to 0
      if (startUs != nullptr) {
        start = *startUs;
      }

      if (endUs != nullptr) {
        // We have a duration limit
        auto duration = *endUs - start;

        return Playback::MediaPlaybackItem(
          childSource,
          TimeSpan(std::chrono::microseconds(start)),
          TimeSpan(std::chrono::microseconds(duration))
        );
      } else {
        return Playback::MediaPlaybackItem(
          childSource,
          TimeSpan(std::chrono::microseconds(start))
        );
      }
    } else {
      return Playback::MediaPlaybackItem(createMediaSource(source));
    }
  }

  /**
  * Creates a single MediaSource.
  */
  MediaSource AudioPlayer::createMediaSource(const flutter::EncodableMap& source) const {
      const std::string* type = std::get_if<std::string>(ValueOrNull(source, "type"));
      if (type->compare("progressive") == 0 || type->compare("dash") == 0 || type->compare("hls") == 0) {
          const auto* uri = std::get_if<std::string>(ValueOrNull(source, "uri"));
          if (!uri) throw std::invalid_argument("Missing audio source URI");
          std::string sourceUri;
          if (uri->rfind("file:", 0) == 0) {
              // Windows.Foundation.Uri uses the current code page to interpret
              // escapes; Dart uses UTF-8. For MP3/WAV open the exact decoded
              // filename as a read-only stream, without reparsing it as a URI.
              const auto dot = uri->find_last_of('.');
              auto extension = dot == std::string::npos ? "" : uri->substr(dot);
              for (auto& c : extension) {
                if ('A' <= c && c <= 'Z') c = static_cast<char>(c + ('a' - 'A'));
              }
              if (extension == ".mp3" || extension == ".wav") {
                const auto path = TO_WIDESTRING(
                    just_audio_windows::FileUriToUtf8Path(*uri));
                if (path.empty()) throw std::invalid_argument("Invalid UTF-8 file path");
                using winrt::Windows::Storage::Streams::IRandomAccessStream;
                IRandomAccessStream stream{nullptr};
                winrt::check_hresult(::CreateRandomAccessStreamOnFile(
                    path.c_str(),
                    static_cast<DWORD>(winrt::Windows::Storage::FileAccessMode::Read),
                    winrt::guid_of<IRandomAccessStream>(),
                    winrt::put_abi(stream)));
                return MediaSource::CreateFromStream(
                    stream, extension == ".mp3" ? L"audio/mpeg" : L"audio/wav");
              }
              sourceUri = *uri;
          } else {
              UrlDecode(*uri, sourceUri);
          }
          return MediaSource::CreateFromUri(
              Uri(TO_WIDESTRING(sourceUri))
          );
      }
      else {
          throw std::invalid_argument("Source is unsupported or can not be nested: " + *type);
      }
  }


  // just_audio 0.10.5 ignores EventChannel error envelopes. Publish its
  // regular playback-event map with the HRESULT so errorStream receives it.
  void broadcastFailure(int32_t hresult, const std::string& message) {
    const auto now = std::chrono::system_clock::now();
    auto event = flutter::EncodableMap{
      {EncodableValue("processingState"), EncodableValue(3)},
      {EncodableValue("updatePosition"), EncodableValue(int64_t{0})},
      {EncodableValue("updateTime"), EncodableValue(TO_MILLISECONDS(now.time_since_epoch()))},
      {EncodableValue("bufferedPosition"), EncodableValue(int64_t{0})},
      {EncodableValue("errorCode"), EncodableValue(hresult)},
      {EncodableValue("errorMessage"), EncodableValue(message)},
    };
    event_sink_->Success(event);
  }

  void AudioPlayer::broadcastState() {
    try {
      broadcastPlaybackEvent();
    } catch (winrt::hresult_error const& ex) {
      std::cerr << "[just_audio_windows] Broadcast event error: " << winrt::to_string(ex.message()) << std::endl;
    }

    try {
      broadcastDataEvent();
    } catch (winrt::hresult_error const& ex) {
      std::cerr << "[just_audio_windows] Broadcast data error: " << winrt::to_string(ex.message()) << std::endl;
    }
  }

  void AudioPlayer::broadcastPlaybackEvent() {
    auto session = mediaPlayer.PlaybackSession();

    auto eventData = flutter::EncodableMap();

    auto duration = TO_MICROSECONDS(session.NaturalDuration());

    auto now = std::chrono::system_clock::now();

    // Try to get the buffering progress or use 1 if an error occurs
    double bufferingProgress;
    try
    {
      bufferingProgress = session.BufferingProgress();
    }
    catch (...)
    {
      // If an error occurs, log it and use 1 as the buffering progress
      std::cerr << "[just_audio_windows]: Broadcast playback event error: Error accessing BufferingProgress. Using default value of 1." << std::endl;
      bufferingProgress = 1;
    }

    eventData[flutter::EncodableValue("processingState")] = flutter::EncodableValue(processingState(session.PlaybackState()));
    eventData[flutter::EncodableValue("updatePosition")] = flutter::EncodableValue(TO_MICROSECONDS(session.Position())); //int
    eventData[flutter::EncodableValue("updateTime")] = flutter::EncodableValue(TO_MILLISECONDS(now.time_since_epoch())); //int
    eventData[flutter::EncodableValue("bufferedPosition")] = flutter::EncodableValue((int64_t)(duration * bufferingProgress)); //int
    eventData[flutter::EncodableValue("duration")] = flutter::EncodableValue(duration); //int

    if (mediaPlaybackList.Items().Size() > 0) {
      int64_t currentIndex = mediaPlaybackList.CurrentItemIndex();
      if (currentIndex != 4294967295) { // UINT32_MAX - 1
        eventData[flutter::EncodableValue("currentIndex")] = flutter::EncodableValue(currentIndex); //int
      }
    } else {
      eventData[flutter::EncodableValue("currentIndex")] = flutter::EncodableValue(0); //int
    }

    event_sink_->Success(eventData);
  }

  int AudioPlayer::processingState(Playback::MediaPlaybackState state) {
    auto session = mediaPlayer.PlaybackSession();

    if (state == Playback::MediaPlaybackState::None) {
      return 0; //idle
    } else if (state == Playback::MediaPlaybackState::Opening) {
      return 1; //loading
    } else if (state == Playback::MediaPlaybackState::Buffering) {
      return 2;//buffering
    } else if (session.Position().count() == session.NaturalDuration().count()) {
      return 4; //completed
    }
    return 3; //ready
  }

  void AudioPlayer::broadcastDataEvent() {
    auto session = mediaPlayer.PlaybackSession();
    auto eventData = flutter::EncodableMap();

    auto isPlaying = session.PlaybackState() == Playback::MediaPlaybackState::Playing;

    eventData[flutter::EncodableValue("playing")] = flutter::EncodableValue(isPlaying);
    eventData[flutter::EncodableValue("volume")] = flutter::EncodableValue(mediaPlayer.Volume());
    eventData[flutter::EncodableValue("speed")] = flutter::EncodableValue(session.PlaybackRate());
    eventData[flutter::EncodableValue("loopMode")] = flutter::EncodableValue(getLoopMode());
    eventData[flutter::EncodableValue("shuffleMode")] = flutter::EncodableValue(getShuffleMode());

    data_sink_->Success(eventData);
  }

  int AudioPlayer::getLoopMode() {
    if (mediaPlayer.IsLoopingEnabled()) {
      // one
      return 1;
    } else if (mediaPlaybackList.AutoRepeatEnabled()) {
      // all
      return 2;
    } else {
      // pff
      return 0;
    }
  }

  int AudioPlayer::getShuffleMode() {
    // TODO(bdlukaa): playlists
    return 0;
  }

  flutter::EncodableMap AudioPlayer::collectIcyMetadata() {
    auto icyData = flutter::EncodableMap();

    // TODO: Icy Metadata
    // mediaPlayer.PlaybackMediaMarkers();

    return icyData;
  }

  /// Transforms a num into positive, if negative
  int negativeToPositive(int num) {
    if (num < 0) { return num * (-1); }
    return num;
  }

  void AudioPlayer::seekToItem(uint32_t index) {
    if (index >= mediaPlaybackList.Items().Size()) {
      return;
    }

    try {
      mediaPlaybackList.MoveTo(index);
    } catch (winrt::hresult_error const& ex) {
      std::cerr << "[just_audio_windows] Failed to seek to item: " << winrt::to_string(ex.message()) << std::endl;
    }

    broadcastState();
  }

  void AudioPlayer::seekToPosition(int64_t microseconds) {
    mediaPlayer.Position(TimeSpan(std::chrono::microseconds(microseconds)));

    broadcastState();
  }

  void AudioPlayer::setShuffleOrder(const flutter::EncodableMap& source) {
    const std::string* type = std::get_if<std::string>(ValueOrNull(source, "type"));
    // const std::string* id = std::get_if<std::string>(ValueOrNull(source, "id"));

    if (type->compare("concatenating") == 0) {
      const auto* shuffleOrder = std::get_if<flutter::EncodableList>(ValueOrNull(source, "shuffleOrder"));

      // A copy of mediaPlaybackList.Items()
      std::vector<Playback::MediaPlaybackItem> itemsCopy {};
      for (auto item : mediaPlaybackList.Items()) {
        itemsCopy.push_back(item);
      }

      // then we apply the suffling to itemsCopy
      for (int i = 0; i < ((int) shuffleOrder->size()); i++) {
        auto item = itemsCopy.at(i);

        auto insertAt = (*shuffleOrder).at(i).LongValue();

        // delete the item at i
        itemsCopy.erase(itemsCopy.begin() + i);
        itemsCopy.insert(itemsCopy.begin() + insertAt, item);
      }

      // and finnaly provide it to the player list
      mediaPlaybackList.SetShuffledItems(itemsCopy);

      itemsCopy.clear();
      itemsCopy.shrink_to_fit();

      const auto* children = std::get_if<flutter::EncodableList>(ValueOrNull(source, "children"));
      for (auto child : *children) {
        setShuffleOrder(std::get<flutter::EncodableMap>(child));
      }
    } else if (type->compare("looping") == 0) {
      const flutter::EncodableMap* child = std::get_if<flutter::EncodableMap>(ValueOrNull(source, "child"));
      setShuffleOrder(*child);
    } else {
      // can not shuffle a single-audio media source
    }
  }

};
