/*
 * SPDX-License-Identifier: GPL-2.0-or-later
 *
 * Oculus Desktop: replaces the greetd conversation when the greeter runs as an
 * in-session lock screen (com.oculusdesktop.greeter --lock). Authenticates the current
 * user through the pantheon-screenlock PAM service and unlocks the logind session.
 */

[DBus (name = "org.freedesktop.login1.Session")]
private interface Greeter.LogindSession : GLib.Object {
    public abstract void unlock () throws GLib.Error;
    public abstract void set_locked_hint (bool locked) throws GLib.Error;
}

[DBus (name = "org.freedesktop.login1.Manager")]
private interface Greeter.LogindManager : GLib.Object {
    public abstract GLib.ObjectPath get_session (string session_id) throws GLib.Error;
}

public class Greeter.LockClient : Greeter.GreetdClient {
    private const string PAM_SERVICE = "pantheon-screenlock";
    // Oculus Desktop: without PIN sign-in, for a lock screen an RDP client can type into
    private const string PAM_SERVICE_REMOTE = "pantheon-screenlock-remote";

    private static unowned LockClient? instance = null;

    public LockClient () {
        base (null);
        instance = this;
    }

    public override void authenticate (string username) throws GLib.Error {
        cancel_authentication ();

        is_authenticated = false;
        in_authentication = true;
        was_prompted = false;
        was_answered = false;
        GreeterPam.start (
            remote_client_connected () ? PAM_SERVICE_REMOTE : PAM_SERVICE, username, on_pam_message, on_pam_done
        );
    }

    private static bool remote_client_connected () {
        try {
            var bus = GLib.Bus.get_sync (GLib.BusType.SESSION);
            var reply = bus.call_sync (
                "com.oculusdesktop.gala", "/com/oculusdesktop/gala/RemoteAccess", "com.oculusdesktop.gala.RemoteAccess",
                "GetRemoteDesktopClient", null, new GLib.VariantType ("(b)"), GLib.DBusCallFlags.NONE, 2000
            );
            return reply.get_child_value (0).get_boolean ();
        } catch (GLib.Error e) {
            // A compositor without the interface cannot have an RDP client to tell us about
            debug ("Could not ask about remote clients: %s", e.message);
            return false;
        }
    }

    public override void respond (string response) throws GLib.Error {
        was_answered = true;
        GreeterPam.respond (response);
    }

    public override void cancel_authentication () {
        if (!in_authentication) {
            return;
        }

        in_authentication = false;
        GreeterPam.cancel ();
    }

    public override void start_session_sync (string key) throws GLib.Error {
        string? session_id = GLib.Environment.get_variable ("XDG_SESSION_ID");

        var manager = GLib.Bus.get_proxy_sync<Greeter.LogindManager> (
            GLib.BusType.SYSTEM, "org.freedesktop.login1", "/org/freedesktop/login1"
        );

        GLib.ObjectPath? path = null;
        if (session_id != null) {
            path = manager.get_session (session_id);
        } else {
            // The lock greeter is started by the systemd user manager (gala@wayland.service), which does not
            // carry XDG_SESSION_ID, and /org/freedesktop/login1/session/self does not resolve for processes
            // outside a login session, so pick the user's own seat session (the graphical one) instead.
            unowned var user_name = GLib.Environment.get_user_name ();
            var connection = GLib.Bus.get_sync (GLib.BusType.SYSTEM);
            var reply = connection.call_sync (
                "org.freedesktop.login1", "/org/freedesktop/login1", "org.freedesktop.login1.Manager",
                "ListSessions", null, new GLib.VariantType ("(a(susso))"), GLib.DBusCallFlags.NONE, -1
            );

            // Entries are (id, uid, user, seat, object path); sessions without a seat are ssh/manager sessions
            var sessions = reply.get_child_value (0);
            for (size_t i = 0; i < sessions.n_children (); i++) {
                var entry = sessions.get_child_value (i);
                if (entry.get_child_value (2).get_string () == user_name && entry.get_child_value (3).get_string () != "") {
                    path = new GLib.ObjectPath (entry.get_child_value (4).get_string ());
                    break;
                }
            }

            if (path == null) {
                throw new GLib.IOError.NOT_FOUND ("No graphical logind session found for this user");
            }
        }

        var session = GLib.Bus.get_proxy_sync<Greeter.LogindSession> (
            GLib.BusType.SYSTEM, "org.freedesktop.login1", path
        );
        session.unlock ();
    }

    private static void on_pam_message (string text, int style) {
        if (instance == null) {
            return;
        }

        switch (style) {
            case 0:
                instance.show_prompt (text, Greeter.PromptType.SECRET);
                break;
            case 1:
                instance.show_prompt (text, Greeter.PromptType.QUESTION);
                break;
            case 2:
                instance.show_message (text, Greeter.MessageType.INFO);
                break;
            default:
                instance.show_message (text, Greeter.MessageType.ERROR);
                break;
        }
    }

    private static void on_pam_done (bool success) {
        if (instance == null) {
            return;
        }

        instance.finish (success);
    }

    private void finish (bool success) {
        in_authentication = false;
        is_authenticated = success;
        authentication_complete ();
    }
}
