/*
 * Copyright 2023-2025 elementary, Inc. <https://elementary.io>
 * Copyright 2023 Corentin Noël <tintou@noel.tf>
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

namespace Pantheon.Desktop {
    [CCode (cheader_filename = "pantheon-desktop-shell-client-protocol.h", cname = "struct io_elementary_pantheon_shell_v1", cprefix = "io_elementary_pantheon_shell_v1_", free_function = "io_elementary_pantheon_shell_v1_destroy")]
    public class Shell : Wl.Proxy {
        [CCode (cheader_filename = "pantheon-desktop-shell-client-protocol.h", cname = "io_elementary_pantheon_shell_v1_interface")]
        public static Wl.Interface iface;
        public void set_user_data (void* user_data);
        public void* get_user_data ();
        public uint32 get_version ();
        public Pantheon.Desktop.ExtendedBehavior get_extended_behavior (Wl.Surface surface);
        public Pantheon.Desktop.Greeter get_greeter (Wl.Surface surface);

    }
    [CCode (cheader_filename = "pantheon-desktop-shell-client-protocol.h", cname = "struct io_elementary_pantheon_extended_behavior_v1", cprefix = "io_elementary_pantheon_extended_behavior_v1_", free_function = "io_elementary_pantheon_extended_behavior_v1_destroy")]
    public class ExtendedBehavior : Wl.Proxy {
        [CCode (cheader_filename = "pantheon-desktop-shell-client-protocol.h", cname = "io_elementary_pantheon_extended_behavior_v1_interface")]
        public static Wl.Interface iface;
        public void set_user_data (void* user_data);
        public void* get_user_data ();
        public uint32 get_version ();
        public void set_keep_above ();
    }

    [CCode (cheader_filename = "pantheon-desktop-shell-client-protocol.h", cname = "struct io_elementary_pantheon_greeter_v1", cprefix = "io_elementary_pantheon_greeter_v1_", free_function = "io_elementary_pantheon_greeter_v1_destroy")]
    public class Greeter : Wl.Proxy {
        [CCode (cheader_filename = "pantheon-desktop-shell-client-protocol.h", cname = "io_elementary_pantheon_greeter_v1_interface")]
        public static Wl.Interface iface;
        public void set_user_data (void* user_data);
        public void* get_user_data ();
        public uint32 get_version ();
        public void make_greeter ();
    }
}
