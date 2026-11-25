/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#include <LibCore/SocketAddress.h>
#include <LibCore/System.h>

namespace Core::SocketSignal {

#if defined(AK_OS_IOS) && !defined(MSG_NOSIGNAL)
// The iOS 12 SDK exposes only the socket-wide variant.
constexpr int send_flags = 0;
inline ErrorOr<void> suppress_on_fd(int fd)
{
    int enabled = 1;
    return System::setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled));
}
#else
constexpr int send_flags = MSG_NOSIGNAL;
inline ErrorOr<void> suppress_on_fd(int) { return {}; }
#endif

}
