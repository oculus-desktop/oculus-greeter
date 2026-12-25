/*
 * SPDX-License-Identifier: GPL-2.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 *
 * Minimal greetd IPC client (https://man.sr.ht/~kennylevinsen/greetd/):
 * 4-byte native-endian length prefix followed by a JSON payload over $GREETD_SOCK.
 * The API is kept small and signal based so MainWindow stays small.
 */

public enum Greeter.MessageType {
    INFO,
    ERROR
}

public enum Greeter.PromptType {
    QUESTION,
    SECRET
}

public class Greeter.SessionInfo : GLib.Object {
    public string key { get; construct; }
    public string name { get; construct; }
    public string[] argv { get; construct; }
    // DesktopNames from the session file, joined with ':' (what a display manager exports as XDG_CURRENT_DESKTOP)
    public string desktop_names { get; construct; }

    public SessionInfo (string key, string name, string[] argv, string desktop_names = "") {
        Object (key: key, name: name, argv: argv, desktop_names: desktop_names);
    }
}

public class Greeter.GreetdClient : GLib.Object {
    public signal void show_message (string text, Greeter.MessageType type);
    public signal void show_prompt (string text, Greeter.PromptType type);
    public signal void authentication_complete ();
    // Oculus Desktop: progress of the home folder migration (pam_oculus_home_migrate): "state NAME" or "progress DONE TOTAL"
    public signal void migration (string status);

    private const string MIGRATION_PREFIX = "oculus-home-migrate:";
    // A question from the migration, answered with answer_migration ()
    private const string MIGRATION_QUESTION = "oculus-home-migrate?:";

    // While true the conversation is being read in the background, and nothing else may be sent over it
    public bool migrating { get; private set; default = false; }

    public bool is_authenticated { get; protected set; default = false; }
    public bool in_authentication { get; protected set; default = false; }
    // Whether the current attempt got as far as asking the user for something
    public bool was_prompted { get; protected set; default = false; }
    // Whether the user's answer has been sent: being asked again after that means it was not accepted
    public bool was_answered { get; protected set; default = false; }

    // Greeter-side policy, read from com.oculusdesktop.greeter.conf ([greeter] section)
    public bool show_manual_login_hint { get; private set; default = false; }
    public bool hide_users_hint { get; private set; default = false; }

    private GLib.SocketConnection? connection = null;
    private GLib.List<Greeter.SessionInfo> sessions;

    public GreetdClient (GLib.KeyFile? conf) {
        if (conf != null) {
            try {
                show_manual_login_hint = conf.get_boolean ("greeter", "show-manual-login");
            } catch (Error e) {
                debug (e.message);
            }
            try {
                hide_users_hint = conf.get_boolean ("greeter", "hide-users");
            } catch (Error e) {
                debug (e.message);
            }
        }

        show_prompt.connect (() => was_prompted = true);
        load_sessions ();
    }

    public unowned GLib.List<Greeter.SessionInfo> get_sessions () {
        return sessions;
    }

    private static string read_desktop_names (GLib.KeyFile keyfile) {
        try {
            return string.joinv (":", keyfile.get_string_list ("Desktop Entry", "DesktopNames"));
        } catch (Error e) {
            return "";
        }
    }

    private static bool is_set (GLib.KeyFile keyfile, string key) throws GLib.KeyFileError {
        return keyfile.has_key ("Desktop Entry", key) && keyfile.get_boolean ("Desktop Entry", key);
    }

    private void load_sessions () {
        sessions = new GLib.List<Greeter.SessionInfo> ();

        string[] dirs = {};
        var env_dirs = GLib.Environment.get_variable ("GREETD_SESSION_DIRS");
        if (env_dirs != null) {
            dirs = env_dirs.split (":");
        } else {
            dirs = { "/usr/share/wayland-sessions" };
        }

        foreach (unowned string dir_path in dirs) {
            try {
                var dir = GLib.Dir.open (dir_path);
                string? name;
                while ((name = dir.read_name ()) != null) {
                    if (!name.has_suffix (".desktop")) {
                        continue;
                    }

                    var keyfile = new GLib.KeyFile ();
                    try {
                        keyfile.load_from_file (GLib.Path.build_filename (dir_path, name), GLib.KeyFileFlags.NONE);
                        // Both are optional
                        if (is_set (keyfile, "Hidden") || is_set (keyfile, "NoDisplay")) {
                            continue;
                        }
                    } catch (Error e) {
                        warning ("Unable to read session %s: %s", name, e.message);
                        continue;
                    }

                    try {
                        var exec = keyfile.get_string ("Desktop Entry", "Exec");
                        string[] argv;
                        GLib.Shell.parse_argv (exec, out argv);
                        sessions.append (new Greeter.SessionInfo (
                            name.substring (0, name.length - ".desktop".length),
                            keyfile.get_locale_string ("Desktop Entry", "Name"),
                            argv,
                            read_desktop_names (keyfile)
                        ));
                    } catch (Error e) {
                        warning ("Invalid session %s: %s", name, e.message);
                    }
                }
            } catch (Error e) {
                debug ("Unable to read sessions from %s: %s", dir_path, e.message);
            }
        }
    }

    private void ensure_connected () throws GLib.Error {
        if (connection != null && !connection.is_closed ()) {
            return;
        }

        var path = GLib.Environment.get_variable ("GREETD_SOCK");
        if (path == null) {
            throw new GLib.IOError.NOT_CONNECTED ("GREETD_SOCK is not set; not running under greetd");
        }

        var client = new GLib.SocketClient ();
        connection = client.connect (new GLib.UnixSocketAddress (path));
    }

    private Json.Object request (Json.Object req) throws GLib.Error {
        send (req);
        var in_stream = connection.input_stream;
        var rheader = new uint8[4];
        in_stream.read_all (rheader, null, null);
        var body = new uint8[body_length (rheader)];
        in_stream.read_all (body, null, null);
        return parse (body);
    }

    private void send (Json.Object req) throws GLib.Error {
        ensure_connected ();

        var generator = new Json.Generator ();
        var root = new Json.Node (Json.NodeType.OBJECT);
        root.set_object (req);
        generator.root = root;
        size_t len;
        var data = generator.to_data (out len);

        var out_stream = connection.output_stream;
        var header = new uint8[4];
        *((uint32*) header) = (uint32) len;
        out_stream.write_all (header, null);
        out_stream.write_all (data.data[0:len], null);
    }

    private uint32 body_length (uint8[] header) throws GLib.Error {
        uint32 length = *((uint32*) header);
        if (length == 0 || length > 1024 * 1024) {
            throw new GLib.IOError.INVALID_DATA ("Invalid greetd response length");
        }

        return length;
    }

    private Json.Object parse (uint8[] body) throws GLib.Error {
        var parser = new Json.Parser ();
        parser.load_from_data ((string) body, body.length);
        return parser.get_root ().get_object ();
    }

    // Acknowledges a message (or answers a question) and waits for the next one without freezing the screen
    public async void answer_migration (string response = "") {
        if (!migrating) {
            return;
        }

        try {
            var request = new_request ("post_auth_message_response");
            if (response != "") {
                request.set_string_member ("response", response);
            }

            send (request);
            var header = new uint8[4];
            yield connection.input_stream.read_all_async (header, Priority.DEFAULT, null, null);
            var body = new uint8[body_length (header)];
            yield connection.input_stream.read_all_async (body, Priority.DEFAULT, null, null);
            handle_response (parse (body));
        } catch (Error e) {
            warning ("greetd: %s", e.message);
            migrating = false;
            in_authentication = false;
            connection = null;
            show_message (e.message, Greeter.MessageType.ERROR);
            authentication_complete ();
        }
    }

    private Json.Object new_request (string type) {
        var obj = new Json.Object ();
        obj.set_string_member ("type", type);
        return obj;
    }

    public virtual void authenticate (string username) throws GLib.Error {
        cancel_authentication ();

        is_authenticated = false;
        in_authentication = true;
        was_prompted = false;
        was_answered = false;

        var req = new_request ("create_session");
        req.set_string_member ("username", username);
        handle_response (request (req));
    }

    public virtual void respond (string response) throws GLib.Error {
        var req = new_request ("post_auth_message_response");
        req.set_string_member ("response", response);
        was_answered = true;
        handle_response (request (req));
    }

    public virtual void cancel_authentication () {
        if (!in_authentication || migrating) {
            return;
        }

        in_authentication = false;
        try {
            request (new_request ("cancel_session"));
        } catch (Error e) {
            debug ("cancel_session: %s", e.message);
            connection = null;
        }
    }

    private void handle_response (Json.Object resp) throws GLib.Error {
        var type = resp.get_string_member ("type");
        if (type == "success" || type == "error") {
            migrating = false;
        }

        switch (type) {
            case "success":
                in_authentication = false;
                is_authenticated = true;
                authentication_complete ();
                break;
            case "auth_message":
                var text = resp.get_string_member ("auth_message");
                // The migration gave up and sign-in is carrying on by the usual route
                if (migrating && !text.has_prefix (MIGRATION_PREFIX) && !text.has_prefix (MIGRATION_QUESTION)) {
                    migrating = false;
                    migration ("done");
                }

                switch (resp.get_string_member ("auth_message_type")) {
                    case "visible":
                        if (text.has_prefix (MIGRATION_QUESTION)) {
                            migrating = true;
                            migration ("ask " + text.substring (MIGRATION_QUESTION.length));
                            break;
                        }

                        show_prompt (text, Greeter.PromptType.QUESTION);
                        break;
                    case "secret":
                        show_prompt (text, Greeter.PromptType.SECRET);
                        break;
                    case "error":
                        show_message (text, Greeter.MessageType.ERROR);
                        answer_info ();
                        break;
                    default:
                        if (text.has_prefix (MIGRATION_PREFIX)) {
                            migrating = true;
                            migration (text.substring (MIGRATION_PREFIX.length));
                            answer_migration.begin ();
                            break;
                        }

                        show_message (text, Greeter.MessageType.INFO);
                        answer_info ();
                        break;
                }
                break;
            default: // "error"
                warning ("greetd: %s", resp.has_member ("description") ? resp.get_string_member ("description") : "error");
                // The session must be cancelled before another one can be created
                in_authentication = true;
                cancel_authentication ();
                is_authenticated = false;
                authentication_complete ();
                break;
        }
    }

    // info/error messages need an (empty) acknowledgement for the conversation to proceed
    private void answer_info () throws GLib.Error {
        var req = new_request ("post_auth_message_response");
        handle_response (request (req));
    }

    public virtual void start_session_sync (string key) throws GLib.Error {
        Greeter.SessionInfo? session = null;
        foreach (unowned var s in sessions) {
            if (s.key == key) {
                session = s;
                break;
            }
        }

        if (session == null) {
            throw new GLib.IOError.NOT_FOUND ("Unknown session '%s'".printf (key));
        }

        var cmd = new Json.Array ();
        foreach (unowned string arg in session.argv) {
            cmd.add_string_element (arg);
        }

        var env = new Json.Array ();
        env.add_string_element ("XDG_SESSION_TYPE=wayland");
        // Session files declare DesktopNames; display managers export it as XDG_CURRENT_DESKTOP. Without it
        // Pantheon apps (System Settings checks for exactly "Pantheon") refuse to start.
        if (session.desktop_names != "") {
            env.add_string_element ("XDG_CURRENT_DESKTOP=%s".printf (session.desktop_names));
        }
        // logind session metadata (pam_systemd reads these from the PAM environment): Pantheon sessions are all "pantheon"
        env.add_string_element ("XDG_SESSION_DESKTOP=%s".printf (key.has_prefix ("pantheon") ? "pantheon" : key));

        var req = new_request ("start_session");
        req.set_array_member ("cmd", cmd);
        req.set_array_member ("env", env);

        var resp = request (req);
        if (resp.get_string_member ("type") != "success") {
            throw new GLib.IOError.FAILED (resp.has_member ("description") ? resp.get_string_member ("description") : "greetd refused to start the session");
        }
    }
}
