#include "camera_format.h"

#include <dshow.h>
#include <dvdmedia.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <cctype>
#include <memory>
#include <string>

#include "utils.h"

namespace {

std::string LowerAscii(std::string value) {
  for (char& ch : value) {
    ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
  }
  return value;
}

bool LooksVirtual(const std::string& name) {
  const std::string lower = LowerAscii(name);
  return lower.find("obs") != std::string::npos ||
         lower.find("virtual") != std::string::npos ||
         lower.find("manycam") != std::string::npos ||
         lower.find("vcam") != std::string::npos ||
         lower.find("droidcam") != std::string::npos ||
         lower.find("iriun") != std::string::npos;
}

bool ContainsIgnoreCase(const std::string& haystack, const std::string& needle) {
  if (needle.empty()) return false;
  return LowerAscii(haystack).find(LowerAscii(needle)) != std::string::npos;
}

void FreeMediaType(AM_MEDIA_TYPE* media_type) {
  if (media_type == nullptr) return;
  if (media_type->cbFormat != 0) {
    CoTaskMemFree(media_type->pbFormat);
    media_type->cbFormat = 0;
    media_type->pbFormat = nullptr;
  }
  if (media_type->pUnk != nullptr) {
    media_type->pUnk->Release();
    media_type->pUnk = nullptr;
  }
  CoTaskMemFree(media_type);
}

bool ReadFormat(IBaseFilter* filter, int* width, int* height, int* fps) {
  IEnumPins* pins = nullptr;
  if (FAILED(filter->EnumPins(&pins)) || pins == nullptr) return false;

  bool found = false;
  IPin* pin = nullptr;
  while (!found && pins->Next(1, &pin, nullptr) == S_OK) {
    PIN_DIRECTION direction = PINDIR_INPUT;
    pin->QueryDirection(&direction);
    if (direction == PINDIR_OUTPUT) {
      IAMStreamConfig* config = nullptr;
      if (SUCCEEDED(pin->QueryInterface(IID_IAMStreamConfig,
                                        reinterpret_cast<void**>(&config))) &&
          config != nullptr) {
        AM_MEDIA_TYPE* media_type = nullptr;
        if (SUCCEEDED(config->GetFormat(&media_type)) && media_type != nullptr &&
            media_type->pbFormat != nullptr) {
          LONG frame_time = 0;
          if (media_type->formattype == FORMAT_VideoInfo) {
            auto* info = reinterpret_cast<VIDEOINFOHEADER*>(media_type->pbFormat);
            *width = info->bmiHeader.biWidth;
            *height = info->bmiHeader.biHeight < 0 ? -info->bmiHeader.biHeight
                                                   : info->bmiHeader.biHeight;
            frame_time = static_cast<LONG>(info->AvgTimePerFrame);
            found = *width > 0 && *height > 0;
          } else if (media_type->formattype == FORMAT_VideoInfo2) {
            auto* info = reinterpret_cast<VIDEOINFOHEADER2*>(media_type->pbFormat);
            *width = info->bmiHeader.biWidth;
            *height = info->bmiHeader.biHeight < 0 ? -info->bmiHeader.biHeight
                                                   : info->bmiHeader.biHeight;
            frame_time = static_cast<LONG>(info->AvgTimePerFrame);
            found = *width > 0 && *height > 0;
          }
          if (found) {
            *fps = frame_time > 0 ? static_cast<int>(10000000 / frame_time) : 30;
            if (*fps <= 0) *fps = 30;
          }
        }
        FreeMediaType(media_type);
        config->Release();
      }
    }
    pin->Release();
  }
  pins->Release();
  return found;
}

std::string PropertyText(IPropertyBag* bag, const wchar_t* key) {
  VARIANT value;
  VariantInit(&value);
  std::string text;
  if (SUCCEEDED(bag->Read(key, &value, nullptr)) && value.vt == VT_BSTR &&
      value.bstrVal != nullptr) {
    text = Utf8FromUtf16(value.bstrVal);
  }
  VariantClear(&value);
  return text;
}

flutter::EncodableValue CaptureFormat(const std::string& device_id,
                                      const std::string& label) {
  ICreateDevEnum* devices = nullptr;
  HRESULT hr = CoCreateInstance(CLSID_SystemDeviceEnum, nullptr, CLSCTX_INPROC_SERVER,
                                IID_ICreateDevEnum, reinterpret_cast<void**>(&devices));
  if (FAILED(hr) || devices == nullptr) return flutter::EncodableValue();

  IEnumMoniker* enumerator = nullptr;
  hr = devices->CreateClassEnumerator(CLSID_VideoInputDeviceCategory, &enumerator, 0);
  devices->Release();
  if (hr != S_OK || enumerator == nullptr) return flutter::EncodableValue();

  flutter::EncodableValue result;
  IMoniker* moniker = nullptr;
  while (enumerator->Next(1, &moniker, nullptr) == S_OK) {
    IPropertyBag* bag = nullptr;
    if (SUCCEEDED(moniker->BindToStorage(nullptr, nullptr, IID_IPropertyBag,
                                         reinterpret_cast<void**>(&bag))) &&
        bag != nullptr) {
      const std::string name = PropertyText(bag, L"FriendlyName");
      const std::string path = PropertyText(bag, L"DevicePath");
      LPOLESTR display = nullptr;
      moniker->GetDisplayName(nullptr, nullptr, &display);
      const std::string display_name = Utf8FromUtf16(display);
      if (display != nullptr) CoTaskMemFree(display);

      const bool id_match =
          ContainsIgnoreCase(path, device_id) || ContainsIgnoreCase(device_id, path) ||
          ContainsIgnoreCase(display_name, device_id) ||
          ContainsIgnoreCase(device_id, display_name);
      const bool label_match = !label.empty() &&
                               (LowerAscii(name) == LowerAscii(label) ||
                                ContainsIgnoreCase(name, label) ||
                                ContainsIgnoreCase(label, name));
      const bool wanted = LooksVirtual(name) && (label_match || id_match ||
                                                 (label.empty() && device_id.empty()));

      if (wanted) {
        IBaseFilter* filter = nullptr;
        if (SUCCEEDED(moniker->BindToObject(nullptr, nullptr, IID_IBaseFilter,
                                            reinterpret_cast<void**>(&filter))) &&
            filter != nullptr) {
          int width = 0;
          int height = 0;
          int fps = 30;
          if (ReadFormat(filter, &width, &height, &fps)) {
            flutter::EncodableMap format;
            format[flutter::EncodableValue("width")] = flutter::EncodableValue(width);
            format[flutter::EncodableValue("height")] = flutter::EncodableValue(height);
            format[flutter::EncodableValue("fps")] = flutter::EncodableValue(fps);
            result = flutter::EncodableValue(format);
          }
          filter->Release();
        }
      }
      bag->Release();
    }
    moniker->Release();
    if (!result.IsNull()) break;
  }
  enumerator->Release();
  return result;
}

}  // namespace

void RegisterCameraFormatChannel(flutter::BinaryMessenger* messenger) {
  static std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel;
  channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "onev1/windows_camera",
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() != "captureFormat") {
          result->NotImplemented();
          return;
        }
        std::string device_id;
        std::string label;
        if (call.arguments() != nullptr &&
            std::holds_alternative<flutter::EncodableMap>(*call.arguments())) {
          const auto& args = std::get<flutter::EncodableMap>(*call.arguments());
          auto id = args.find(flutter::EncodableValue("deviceId"));
          if (id != args.end() && std::holds_alternative<std::string>(id->second)) {
            device_id = std::get<std::string>(id->second);
          }
          auto name = args.find(flutter::EncodableValue("label"));
          if (name != args.end() && std::holds_alternative<std::string>(name->second)) {
            label = std::get<std::string>(name->second);
          }
        }
        result->Success(CaptureFormat(device_id, label));
      });
}
