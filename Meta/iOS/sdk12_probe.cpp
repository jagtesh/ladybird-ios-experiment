// SPDX-License-Identifier: BSD-2-Clause
#include <Availability.h>
#include <cerrno>
#include <memory>
#include <signal.h>
#include <sys/socket.h>
#include <unistd.h>

int main()
{
#if __IPHONE_OS_VERSION_MAX_ALLOWED != 120400
#    error "Device probe requires iPhoneOS 12.4 declarations"
#endif
    auto enabled = std::make_unique<int>(1);
    int sockets[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) < 0)
        return 1;
    if (setsockopt(sockets[0], SOL_SOCKET, SO_NOSIGPIPE, enabled.get(), sizeof(int)) < 0)
        return 2;
    close(sockets[1]);
    signal(SIGPIPE, SIG_DFL);
    auto result = send(sockets[0], "x", 1, 0);
    int error = errno;
    close(sockets[0]);
    return result == -1 && error == EPIPE ? 0 : 3;
}
