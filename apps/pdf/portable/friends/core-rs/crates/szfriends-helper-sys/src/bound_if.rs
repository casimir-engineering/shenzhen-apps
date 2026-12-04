//! UDP sockets of this process bound to one interface after the fact (ADR 0027 rule 6, around a VPN): iroh opens its
//! own sockets and offers no hook on them, so the helper finds them by their port among the process's descriptors and
//! sets `IP_BOUND_IF` / `IPV6_BOUND_IF` (read by the kernel at every send of an unconnected socket). Apple platforms
//! only; elsewhere nothing is bound.

/// Binds this process's UDP sockets on `ports` to interface `index` (`None` or 0: unbinds them, the system's routes
/// again). How many it set.
#[cfg(any(target_os = "macos", target_os = "ios"))]
pub fn bind_udp(ports: &[u16], index: Option<u32>) -> usize {
    if ports.is_empty() {
        return 0;
    }
    let value: libc::c_uint = index.unwrap_or(0);
    udp_sockets(ports)
        .into_iter()
        .filter(|&(fd, ipv6)| {
            let (level, name) =
                if ipv6 { (libc::IPPROTO_IPV6, libc::IPV6_BOUND_IF) } else { (libc::IPPROTO_IP, libc::IP_BOUND_IF) };
            let size = std::mem::size_of_val(&value) as libc::socklen_t;
            // SAFETY: `value` lives across the call and `size` is its size; a descriptor closed meanwhile fails.
            unsafe { libc::setsockopt(fd, level, name, (&value as *const libc::c_uint).cast(), size) == 0 }
        })
        .count()
}

#[cfg(not(any(target_os = "macos", target_os = "ios")))]
pub fn bind_udp(_ports: &[u16], _index: Option<u32>) -> usize {
    0
}

/// This process's UDP sockets on one of `ports`, with whether each is IPv6.
#[cfg(any(target_os = "macos", target_os = "ios"))]
fn udp_sockets(ports: &[u16]) -> Vec<(i32, bool)> {
    let mut fds = vec![libc::proc_fdinfo { proc_fd: 0, proc_fdtype: 0 }; 4096];
    let size = (fds.len() * std::mem::size_of::<libc::proc_fdinfo>()) as libc::c_int;
    // SAFETY: the buffer holds `size` bytes; the kernel writes at most that many and says how many it wrote.
    let written =
        unsafe { libc::proc_pidinfo(libc::getpid(), libc::PROC_PIDLISTFDS, 0, fds.as_mut_ptr().cast(), size) };
    let count = (written.max(0) as usize / std::mem::size_of::<libc::proc_fdinfo>()).min(fds.len());
    let mut found = Vec::new();
    for info in &fds[..count] {
        if info.proc_fdtype != libc::PROX_FDTYPE_SOCKET as u32 {
            continue;
        }
        let fd = info.proc_fd;
        let mut kind: libc::c_int = 0;
        let mut length = std::mem::size_of::<libc::c_int>() as libc::socklen_t;
        // SAFETY: `kind` and `length` are valid for writes of their sizes.
        let read = unsafe {
            libc::getsockopt(fd, libc::SOL_SOCKET, libc::SO_TYPE, (&mut kind as *mut libc::c_int).cast(), &mut length)
        };
        if read != 0 || kind != libc::SOCK_DGRAM {
            continue;
        }
        // SAFETY: an all-zero sockaddr_storage is a valid value.
        let mut address: libc::sockaddr_storage = unsafe { std::mem::zeroed() };
        let mut length = std::mem::size_of::<libc::sockaddr_storage>() as libc::socklen_t;
        // SAFETY: the kernel writes at most `length` bytes into `address`.
        let named = unsafe { libc::getsockname(fd, (&mut address as *mut libc::sockaddr_storage).cast(), &mut length) };
        if named != 0 {
            continue;
        }
        let (port, ipv6) = match libc::c_int::from(address.ss_family) {
            // SAFETY: the family says which layout the kernel wrote; sockaddr_storage is large and aligned enough.
            libc::AF_INET => {
                (u16::from_be(unsafe { *(&address as *const _ as *const libc::sockaddr_in) }.sin_port), false)
            }
            // SAFETY: as above.
            libc::AF_INET6 => {
                (u16::from_be(unsafe { *(&address as *const _ as *const libc::sockaddr_in6) }.sin6_port), true)
            }
            _ => continue,
        };
        if ports.contains(&port) {
            found.push((fd, ipv6));
        }
    }
    found
}
