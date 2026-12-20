#include "session/session_state.hpp"
#include "protocol/rtsp/rtsp.h"
#include "protocol/rtsp/rtsp_message.hpp"
#include "protocol/ap2/ap2_event_message_handler.h"
#include "volume/volume_runtime.hpp"
#include <gtest/gtest.h>
#include <array>
#include <format>
#include <memory>
#include <type_traits>
#include <vector>

namespace {
class RtspVolume : public testing::Test {
protected:
  SessionState session{};
  AirPlayVolume previousSharedLevel = sharedVolumeLevel.current();
  int previousMasterSync = config.pa_sync_master_volume;
  static constexpr std::array infoFields{
    &shairport_cfg::airplay_psi, &shairport_cfg::airplay_fex, &shairport_cfg::airplay_device_id,
    &shairport_cfg::airplay_pi, &shairport_cfg::service_name, &shairport_cfg::model,
    &shairport_cfg::srcvers
  };
  std::array<char *, infoFields.size()> previousInfoStrings{};
  char infoString[20] = "Volume contract";

  void SetUp() override {
    session.thread = pthread_self();
    sharedVolumeLevel.remember(AirPlayVolume{-24});
    for (size_t index = 0; index < infoFields.size(); ++index) {
      previousInfoStrings[index] = config.*infoFields[index];
      config.*infoFields[index] = infoString;
    }
  }
  void TearDown() override {
    sharedVolumeLevel.remember(previousSharedLevel);
    config.pa_sync_master_volume = previousMasterSync;
    for (size_t index = 0; index < infoFields.size(); ++index)
      config.*infoFields[index] = previousInfoStrings[index];
  }
  void setVolume(std::string_view text) {
    RtspMessage request, response;
    request.request("SET_PARAMETER");
    request.addHeader("Content-Type", "text/parameters");
    request.replaceBody(std::format("volume: {}\r\n", text));
    rtsp_dispatch_request(&session, &request, &response);
    EXPECT_EQ(response.responseCode(), 200);
  }
  std::string getVolume() {
    RtspMessage request, response;
    request.request("GET_PARAMETER");
    request.replaceBody("volume\r\n");
    rtsp_dispatch_request(&session, &request, &response);
    EXPECT_EQ(response.responseCode(), 200);
    return std::string(response.bodyText());
  }
};

TEST_F(RtspVolume, UnrememberedSessionReportsDefaultSharedVolume) {
  EXPECT_EQ(getVolume(), "\r\nvolume: -24.000000\r\n");
}

TEST_F(RtspVolume, UnrememberedSessionReportsSubsequentSharedVolume) {
  sharedVolumeLevel.remember(AirPlayVolume{-10.25});
  EXPECT_EQ(getVolume(), "\r\nvolume: -10.250000\r\n");
}

TEST_F(RtspVolume, RememberedWireVolumeOverridesLaterSharedChanges) {
  setVolume("-15.1234567");
  sharedVolumeLevel.remember(AirPlayVolume{-5});
  EXPECT_DOUBLE_EQ(suggested_volume(&session), -15.123456954956055);
  EXPECT_EQ(getVolume(), "\r\nvolume: -15.123457\r\n");
}

TEST_F(RtspVolume, MalformedWireVolumeIsAcceptedAsZero) {
  setVolume("not-a-number");
  EXPECT_DOUBLE_EQ(suggested_volume(&session), 0);
  EXPECT_EQ(getVolume(), "\r\nvolume: 0.000000\r\n");
}

TEST_F(RtspVolume, MasterVolumeRejectsMalformedAndOutOfRangeWireLevels) {
  config.pa_sync_master_volume = 1;
  setVolume("-15");
  EXPECT_EQ(session.volumeControl.rememberedLevel(), AirPlayVolume{-15});
  for (const char *value : {"not-a-number", "-5invalid", "1", "-31", "nan"}) {
    setVolume(value);
    EXPECT_EQ(session.volumeControl.rememberedLevel(), AirPlayVolume{-15});
  }
  setVolume("-144");
  EXPECT_EQ(session.volumeControl.rememberedLevel(), AirPlayVolume{-144});
}

TEST_F(RtspVolume, MasterVolumeNotificationUsesAirPlayDeviceVolumeCommand) {
  class RecordingChannel : public EventPlaintextChannel {
  public:
    std::string packet;
    std::ptrdiff_t write(std::span<const uint8_t> bytes) override {
      packet.assign(reinterpret_cast<const char *>(bytes.data()), bytes.size());
      return bytes.size();
    }
    std::ptrdiff_t read(std::span<uint8_t> bytes) override {
      bytes[0] = 'O';
      return 1;
    }
  };
  auto channel = std::make_unique<RecordingChannel>();
  auto *recording = channel.get();
  ASSERT_TRUE(session.eventCommandExchange.attach(std::move(channel)));
  EXPECT_EQ(ap2_event_send_unit_volume_notification(&session, -0.1), -1);
  EXPECT_TRUE(recording->packet.empty());
  ASSERT_GT(ap2_event_send_unit_volume_notification(&session, 0.75), 0);
  const auto separator = recording->packet.find("\r\n\r\n");
  ASSERT_NE(separator, std::string::npos);
  EXPECT_TRUE(recording->packet.starts_with("POST /command RTSP/1.0\r\n"));
  const auto body = std::string_view(recording->packet).substr(separator + 4);
  plist_t parsed = nullptr;
  plist_from_bin(body.data(), body.size(), &parsed);
  const std::unique_ptr<std::remove_pointer_t<plist_t>, decltype(&plist_free)> command(parsed, &plist_free);
  ASSERT_NE(command, nullptr);
  const auto stringValue = [&](const char *key) {
    char *value = nullptr;
    plist_get_string_val(plist_dict_get_item(command.get(), key), &value);
    std::unique_ptr<char, decltype(&std::free)> owned(value, &std::free);
    return std::string(value ? value : "");
  };
  EXPECT_EQ(stringValue("type"), "sendMediaRemoteCommand");
  EXPECT_EQ(stringValue("value"), "dvlc");
  double volume = -1, nestedVolume = -1;
  plist_get_real_val(plist_dict_get_item(command.get(), "volume"), &volume);
  plist_get_real_val(plist_dict_get_item(plist_dict_get_item(command.get(), "params"), "volume"), &nestedVolume);
  EXPECT_DOUBLE_EQ(volume, 0.75);
  EXPECT_DOUBLE_EQ(nestedVolume, 0.75);
}

TEST_F(RtspVolume, WireVolumeAcceptsLeadingWhitespaceAndTrailingText) {
  setVolume("  -12.5remaining");
  EXPECT_DOUBLE_EQ(suggested_volume(&session), -12.5);
  EXPECT_EQ(getVolume(), "\r\nvolume: -12.500000\r\n");
}

TEST_F(RtspVolume, WireRoundingCanProduceTheExactMuteSentinel) {
  setVolume("-144.000001");
  EXPECT_DOUBLE_EQ(suggested_volume(&session), -144);
  EXPECT_EQ(getVolume(), "\r\nvolume: -144.000000\r\n");
}

TEST_F(RtspVolume, InfoPlistPreservesRememberedWireVolumeWithoutDecimalFormatting) {
  setVolume("-15.1234567");
  const std::unique_ptr<std::remove_pointer_t<plist_t>, decltype(&plist_free)>
      info(generateInfoPlist(&session), &plist_free);
  ASSERT_NE(info, nullptr);
  const auto initialVolume = plist_dict_get_item(info.get(), "initialVolume");
  ASSERT_NE(initialVolume, nullptr);
  double reported = 0;
  plist_get_real_val(initialVolume, &reported);
  EXPECT_DOUBLE_EQ(reported, -15.123456954956055);
}
}
