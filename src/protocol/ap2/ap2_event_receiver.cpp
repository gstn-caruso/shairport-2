/*
 * Apple AirPlay 2 Event Receiver. This file is part of Shairport Sync.
 * Copyright (c) Mike Brady 2014--2026
 * All rights reserved.
 *
 * Permission is hereby granted, free of charge, to any person
 * obtaining a copy of this software and associated documentation
 * files (the "Software"), to deal in the Software without
 * restriction, including without limitation the rights to use,
 * copy, modify, merge, publish, distribute, sublicense, and/or
 * sell copies of the Software, and to permit persons to whom the
 * Software is furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be
 * included in all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
 * EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES
 * OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
 * NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
 * HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
 * WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
 * FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
 * OTHER DEALINGS IN THE SOFTWARE.
 */

#include "session/session_state.hpp"
#include "protocol/ap2/ap2_event_receiver.h"
#include "protocol/ap2/ap2_event_message_handler.h"
#include "protocol/ap2/native_event_channel.hpp"
#include "runtime/common.h"
#include "audio/output/pulse_master_volume.hpp"
#include "protocol/rtsp/rtsp.h"
#include "volume/volume_runtime.hpp"
#include <cmath>

static void synchronizeMasterVolume(SessionState *conn) {
  if (!is_principal_session(conn)) return;
  std::optional<AirPlayVolume> changed;
  double previousUnitLevel = 0;
  conn->volumeControl.performEffects([&] {
    const auto master = pulseMasterVolume();
    if (!master || !is_principal_session(conn)) return;
    const auto previous = conn->volumeControl.suggestedLevel(sharedVolumeLevel);
    previousUnitLevel = previous.unitLevel();
    if (std::abs(previousUnitLevel - master->unitLevel()) < 0.001 &&
        previous.isMute() == master->isMute()) return;
    conn->volumeControl.rememberLevel(*master);
    sharedVolumeLevel.remember(*master);
    changed = master;
  });
  if (!changed || !is_principal_session(conn)) return;
  const double target = changed->unitLevel();
  const auto stillCurrent = [&] {
    return is_principal_session(conn) && conn->volumeControl.rememberedLevel() == changed;
  };
  // Small steps avoid large volume jumps on Apple Music clients.
  while (std::abs(target - previousUnitLevel) > 0.1 && stillCurrent()) {
    previousUnitLevel += target > previousUnitLevel ? 0.09 : -0.09;
    if (ap2_event_send_unit_volume_notification(conn, previousUnitLevel) <= 0) return;
    usleep(10000);
  }
  if (stillCurrent()) ap2_event_send_unit_volume_notification(conn, target);
}


void stop_ap2_event_worker(SessionState *conn) {
  conn->eventPortWorker.stop();

  if (conn->airplay_gid != NULL) {
    free(conn->airplay_gid);
    conn->airplay_gid = NULL;
  }
  conn->groupContainsGroupLeader = 0;
  if (conn->dacp_active_remote != NULL) {
    free(conn->dacp_active_remote);
    conn->dacp_active_remote = NULL;
  }
  debug(2, "Connection %d: AP2 Event Receiver Cleanup is complete.", conn->connection_number);
}

std::expected<void,int> start_ap2_event_worker(SessionState *conn,int listener) {
  std::function<void()> synchronize;
  if (pulseMasterVolumeEnabled()) synchronize = [conn] { synchronizeMasterVolume(conn); };
  return conn->eventPortWorker.start(listener,conn->eventCommandExchange,
      [conn](int accepted) {
        return makeInterruptibleNativeEventChannel(accepted,conn->pairingSession.eventChannel());
      },[conn] {
        debug(2,"Connection %d: AP2 Event Receiver accepted a connection",conn->connection_number);
        ap2_event_send_update_info(conn);
      }, std::move(synchronize));
}
