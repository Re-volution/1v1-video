#include "default_audio.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <mmdeviceapi.h>
#include <windows.h>

#include <memory>
#include <string>

#include "utils.h"

namespace {

std::string DefaultEndpointId(EDataFlow flow) {
  IMMDeviceEnumerator* enumerator = nullptr;
  HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
                                __uuidof(IMMDeviceEnumerator),
                                reinterpret_cast<void**>(&enumerator));
  if (FAILED(hr) || enumerator == nullptr) {
    return std::string();
  }

  IMMDevice* device = nullptr;
  // eMultimedia matches the speakers and microphone Windows uses for apps.
  // eCommunications on this machine can be a virtual cable.
  hr = enumerator->GetDefaultAudioEndpoint(flow, eMultimedia, &device);
  enumerator->Release();
  if (FAILED(hr) || device == nullptr) {
    return std::string();
  }

  LPWSTR id = nullptr;
  hr = device->GetId(&id);
  device->Release();
  if (FAILED(hr) || id == nullptr) {
    return std::string();
  }

  std::string utf8 = Utf8FromUtf16(id);
  CoTaskMemFree(id);
  return utf8;
}

}  // namespace

void RegisterDefaultAudioChannel(flutter::BinaryMessenger* messenger) {
  static std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel;
  channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "onev1/windows_audio",
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "defaultInput") {
          result->Success(flutter::EncodableValue(DefaultEndpointId(eCapture)));
          return;
        }
        if (call.method_name() == "defaultOutput") {
          result->Success(flutter::EncodableValue(DefaultEndpointId(eRender)));
          return;
        }
        result->NotImplemented();
      });
}
