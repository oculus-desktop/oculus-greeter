/*
 * Copyright 2018-2026 elementary, Inc. (https://elementary.io)
 *
 * This program is free software; you can redistribute it and/or
 * modify it under the terms of the GNU General Public
 * License as published by the Free Software Foundation; either
 * version 2 of the License, or (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * General Public License for more details.
 *
 * You should have received a copy of the GNU General Public
 * License along with this program; if not, write to the
 * Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
 * Boston, MA 02110-1301 USA.
 *
 * Authors: Corentin Noël <corentin@elementary.io>
 */

public class Greeter.Application : Gtk.Application {
    /**
     * True when running as the in-session lock screen (--lock) instead of the greetd greeter.
     */
    public static bool lock_mode = false;

    private Greeter.GreetdClient greetd_client;

    public Application () {
        Object (
            application_id: "com.oculusdesktop.greeter",
            flags: ApplicationFlags.FLAGS_NONE
        );
    }

    construct {
        Intl.setlocale (LocaleCategory.ALL, "");
        Intl.bind_textdomain_codeset (Constants.GETTEXT_PACKAGE, "UTF-8");
        Intl.textdomain (Constants.GETTEXT_PACKAGE);
        Intl.bindtextdomain (Constants.GETTEXT_PACKAGE, Constants.LOCALE_DIR);
    }

    protected override void startup () {
        base.startup ();

        Granite.init ();

        // In lock mode we run inside the user's session, which already has a real portal and settings
        if (!lock_mode) {
        GLib.Bus.own_name (
            SESSION,
            "org.freedesktop.portal.Desktop",
            NONE,
            (connection, name) => {
                try {
                    connection.register_object ("/org/freedesktop/portal/desktop", SettingsPortal.get_default ());
                } catch (Error e) {
                    critical ("Unable to register the object: %s", e.message);
                }
            },
            () => debug ("org.freedesktop.portal.Desktop acquired"),
            () => debug ("org.freedesktop.portal.Desktop lost")
        );
        }

        unowned var gtk_settings = Gtk.Settings.get_default ();
        unowned var settings_portal = SettingsPortal.get_default ();

        gtk_settings.gtk_application_prefer_dark_theme = settings_portal.prefers_color_scheme == 1;

        settings_portal.notify["prefers-color-scheme"].connect (() => {
            gtk_settings.gtk_application_prefer_dark_theme = settings_portal.prefers_color_scheme == 1;
        });

        var settings = new GLib.Settings ("io.elementary.greeter");

        var greeter_conf = new GLib.KeyFile ();
        try {
            greeter_conf.load_from_file (GLib.Path.build_filename (Constants.CONF_DIR, "com.oculusdesktop.greeter.conf"), GLib.KeyFileFlags.NONE);
        } catch (Error e) {
            critical (e.message);
        }

        if (lock_mode) {
            greetd_client = new Greeter.LockClient ();
        } else {
            greetd_client = new Greeter.GreetdClient (greeter_conf);
        }

        unowned var sessions = greetd_client.get_sessions ();

        // A saved session may no longer be installed (e.g. an image update removed it); starting an
        // unknown session would fail every login, so only honour it if it is still in the list.
        var selected_session = "";
        var saved_session = settings.get_string ("last-session-type");
        foreach (unowned var s in sessions) {
            if (saved_session != "" && s.key == saved_session) {
                selected_session = saved_session;
                break;
            }
        }

        if (selected_session == "" && sessions.length () > 0) {
            // The directory read order is arbitrary; do not let another installed desktop session
            // win by accident. Prefer Pantheon, otherwise the first one found.
            selected_session = sessions.first ().data.key;
            foreach (unowned var s in sessions) {
                if (s.key == "pantheon-wayland") {
                    selected_session = s.key;
                    break;
                }
            }
        }

        var select_session_action = new GLib.SimpleAction.stateful ("select-session", GLib.VariantType.STRING, selected_session);
        var vardict = new GLib.VariantDict ();
        sessions.foreach ((session) => {
            vardict.insert_value (session.name, new GLib.Variant.string (session.key));
        });
        select_session_action.set_state_hint (vardict.end ());

        select_session_action.activate.connect ((param) => {
            if (!select_session_action.get_state ().equal (param)) {
                select_session_action.set_state (param);
            }
        });

        add_action (select_session_action);
    }

    public override void activate () {
        if (active_window == null) {
            add_window (new Greeter.MainWindow (greetd_client));
        }

        active_window.present ();
    }

    /* main (), in Main.vala, apart so that the tests can have their own */
    public static int launch (string[] args) {
        string[] filtered = {};
        foreach (unowned var arg in args) {
            if (arg == "--lock") {
                lock_mode = true;
            } else {
                filtered += arg;
            }
        }

        // Connect to UserManager as early as possible
        Act.UserManager.get_default ();

        return new Greeter.Application ().run (filtered);
    }
}
