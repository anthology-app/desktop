#include "network.h"
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>

gchar **anthology_sync_interface_addresses (void) {
    GPtrArray *addresses = g_ptr_array_new_with_free_func (g_free);
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs (&interfaces) == 0) {
        /* Prefer IPv4 for LAN pairing; IPv6 remains available for private VPNs. */
        const int families[] = {AF_INET, AF_INET6};
        for (guint i = 0; i < G_N_ELEMENTS (families); i++) {
            for (struct ifaddrs *entry = interfaces; entry; entry = entry->ifa_next) {
                if (!entry->ifa_addr || entry->ifa_addr->sa_family != families[i] ||
                    !(entry->ifa_flags & IFF_UP) || !(entry->ifa_flags & IFF_RUNNING) ||
                    (entry->ifa_flags & IFF_LOOPBACK)) continue;
                GInetAddress *address;
                if (families[i] == AF_INET) {
                    struct sockaddr_in *socket_address = (struct sockaddr_in *) entry->ifa_addr;
                    address = g_inet_address_new_from_bytes ((guint8 *) &socket_address->sin_addr, G_SOCKET_FAMILY_IPV4);
                } else {
                    struct sockaddr_in6 *socket_address = (struct sockaddr_in6 *) entry->ifa_addr;
                    address = g_inet_address_new_from_bytes ((guint8 *) &socket_address->sin6_addr, G_SOCKET_FAMILY_IPV6);
                }
                g_ptr_array_add (addresses, g_inet_address_to_string (address));
                g_object_unref (address);
            }
        }
        freeifaddrs (interfaces);
    }
    g_ptr_array_add (addresses, NULL);
    return (gchar **) g_ptr_array_free (addresses, FALSE);
}
