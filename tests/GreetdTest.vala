/*
 * SPDX-License-Identifier: GPL-2.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

// The greetd client against a scripted greetd on a socket, session files from a folder of the test's own, the
// fingerprint messages and the stand-in session manager.

class FakeGreetd : Object {
    private Socket listener;
    private Mutex mutex = Mutex ();
    private Queue<string> replies = new Queue<string> ();
    private GenericArray<string> requests = new GenericArray<string> ();

    public FakeGreetd (string path) throws Error {
        listener = new Socket (SocketFamily.UNIX, SocketType.STREAM, SocketProtocol.DEFAULT);
        listener.bind (new UnixSocketAddress (path), true);
        listener.listen ();
        new Thread<void*> ("greetd", serve);
    }

    public void expect (string reply) {
        mutex.lock ();
        replies.push_tail (reply);
        mutex.unlock ();
    }

    // What has been asked since the last time, as compact JSON
    public string[] take () {
        mutex.lock ();
        string[] result = {};
        foreach (unowned var request in requests.data) {
            result += request;
        }
        requests.remove_range (0, requests.length);
        mutex.unlock ();
        return result;
    }

    private bool read_all (Socket socket, uint8[] buffer) throws Error {
        size_t done = 0;
        while (done < buffer.length) {
            var n = socket.receive (buffer[done:buffer.length]);
            if (n <= 0) {
                return false;
            }
            done += n;
        }
        return true;
    }

    private void* serve () {
        try {
            while (true) {
                var client = listener.accept ();
                while (true) {
                    var header = new uint8[4];
                    if (!read_all (client, header)) {
                        break;
                    }
                    var body = new uint8[*((uint32*) header) + 1];
                    body.length--;
                    if (!read_all (client, body)) {
                        break;
                    }
                    mutex.lock ();
                    requests.add (((string) body).substring (0, body.length));
                    var reply = replies.pop_head () ?? """{"type":"success"}""";
                    mutex.unlock ();
                    var length = (uint32) reply.length;
                    *((uint32*) header) = length;
                    client.send (header);
                    client.send (reply.data);
                }
            }
        } catch (Error e) {
            warning ("fake greetd: %s", e.message);
        }
        return null;
    }
}

FakeGreetd greetd;

string secret (string text) {
    return """{"type":"auth_message","auth_message_type":"secret","auth_message":"%s"}""".printf (text);
}

string info (string text) {
    return """{"type":"auth_message","auth_message_type":"info","auth_message":"%s"}""".printf (text);
}

void test_sessions () {
    var client = new Greeter.GreetdClient (null);
    var found = new HashTable<string, Greeter.SessionInfo> (str_hash, str_equal);
    foreach (unowned var session in client.get_sessions ()) {
        found[session.key] = session;
    }
    // Hidden, unlisted and broken session files are left out
    assert (found.size () == 2);
    var pantheon = found["pantheon-wayland"];
    assert (pantheon.name == "Pantheon" && pantheon.desktop_names == "Pantheon:GNOME");
    assert (string.joinv ("|", pantheon.argv) == "gnome-session|--session=pantheon wayland");
    assert (found["plain"].desktop_names == "");
}

void test_policy () {
    var conf = new KeyFile ();
    conf.set_boolean ("greeter", "show-manual-login", true);
    var client = new Greeter.GreetdClient (conf);
    assert (client.show_manual_login_hint && !client.hide_users_hint);
}

void test_sign_in () {
    var client = new Greeter.GreetdClient (null);
    var prompts = new GenericArray<string> ();
    var messages = new GenericArray<string> ();
    int completed = 0;
    client.show_prompt.connect ((text, type) => prompts.add ("%s %s".printf (type == SECRET ? "secret" : "question", text)));
    client.show_message.connect ((text, type) => messages.add ("%s %s".printf (type == ERROR ? "error" : "info", text)));
    client.authentication_complete.connect (() => completed++);

    try {
        greetd.expect (info ("Welcome"));
        greetd.expect ("""{"type":"auth_message","auth_message_type":"error","auth_message":"Reader busy"}""");
        greetd.expect (secret ("Password:"));
        client.authenticate ("sam");
        assert (client.in_authentication && client.was_prompted && !client.was_answered);
        assert (messages[0] == "info Welcome" && messages[1] == "error Reader busy");
        assert (prompts[0] == "secret Password:");
        var asked = greetd.take ();
        assert (asked[0] == """{"type":"create_session","username":"sam"}""");
        // Messages are acknowledged so that the conversation goes on
        assert (asked.length == 3 && asked[1] == """{"type":"post_auth_message_response"}""");

        greetd.expect ("""{"type":"success"}""");
        client.respond ("hunter2");
        assert (client.is_authenticated && !client.in_authentication && client.was_answered && completed == 1);
        assert (greetd.take ()[0] == """{"type":"post_auth_message_response","response":"hunter2"}""");

        // Refused: the session is cancelled so another can be made
        greetd.expect ("""{"type":"auth_message","auth_message_type":"visible","auth_message":"Name:"}""");
        client.authenticate ("sam");
        assert (prompts[1] == "question Name:");
        greetd.expect ("""{"type":"error","description":"nope"}""");
        client.respond ("wrong");
        assert (!client.is_authenticated && !client.in_authentication && completed == 2);
        asked = greetd.take ();
        assert (asked[asked.length - 1] == """{"type":"cancel_session"}""");

        // Starting another attempt drops the one under way
        greetd.expect (secret ("Password:"));
        client.authenticate ("sam");
        greetd.take ();
        greetd.expect ("""{"type":"success"}""");
        greetd.expect (secret ("Password:"));
        client.authenticate ("alex");
        asked = greetd.take ();
        assert (asked[0] == """{"type":"cancel_session"}""" && "alex" in asked[1]);
    } catch (Error e) {
        error ("%s", e.message);
    }
}

void test_migration () {
    var client = new Greeter.GreetdClient (null);
    var states = new GenericArray<string> ();
    var loop = new MainLoop ();
    client.migration.connect ((status) => {
        states.add (status);
        if (status.has_prefix ("ask ") || status == "done") {
            loop.quit ();
        }
    });
    try {
        greetd.expect (secret ("Password:"));
        client.authenticate ("sam");
        greetd.expect (info ("oculus-home-migrate:state starting"));
        greetd.expect (info ("oculus-home-migrate:progress 1 4"));
        greetd.expect ("""{"type":"auth_message","auth_message_type":"visible","auth_message":"oculus-home-migrate?:battery"}""");
        client.respond ("hunter2");
        loop.run ();
        assert (states[0] == "state starting" && states[1] == "progress 1 4" && states[2] == "ask battery");
        assert (client.migrating);
        greetd.take ();

        // Nothing else may be sent over the conversation meanwhile
        client.cancel_authentication ();
        assert (client.in_authentication && greetd.take ().length == 0);

        // The migration gives up and sign-in carries on the usual way
        greetd.expect (secret ("Password:"));
        client.answer_migration.begin ("skip");
        loop.run ();
        assert (states[states.length - 1] == "done" && !client.migrating);
        assert (greetd.take ()[0] == """{"type":"post_auth_message_response","response":"skip"}""");
    } catch (Error e) {
        error ("%s", e.message);
    }
}

void test_start_session () {
    var client = new Greeter.GreetdClient (null);
    try {
        greetd.expect ("""{"type":"success"}""");
        client.start_session_sync ("pantheon-wayland");
        var request = greetd.take ()[0];
        assert ("\"cmd\":[\"gnome-session\",\"--session=pantheon wayland\"]" in request);
        assert ("\"XDG_CURRENT_DESKTOP=Pantheon:GNOME\"" in request);
        assert ("\"XDG_SESSION_DESKTOP=pantheon\"" in request);

        greetd.expect ("""{"type":"success"}""");
        client.start_session_sync ("plain");
        request = greetd.take ()[0];
        assert (!("XDG_CURRENT_DESKTOP" in request) && "\"XDG_SESSION_DESKTOP=plain\"" in request);
    } catch (Error e) {
        error ("%s", e.message);
    }

    string problem = "";
    try {
        greetd.expect ("""{"type":"error","description":"no seat"}""");
        client.start_session_sync ("plain");
    } catch (Error e) {
        problem = e.message;
    }
    assert (problem == "no seat");
    greetd.take ();
    try {
        client.start_session_sync ("removed-by-an-update");
    } catch (Error e) {
        problem = e.message;
    }
    assert ("removed-by-an-update" in problem && greetd.take ().length == 0);
}

void test_fingerprint_messages () {
    assert (Greeter.FPrintUtils.string_to_messagetext ("Place your finger on the fingerprint reader") == FPRINT_PLACE);
    assert (Greeter.FPrintUtils.string_to_messagetext ("Swipe your right thumb across the fingerprint reader") == FPRINT_SWIPE);
    assert (Greeter.FPrintUtils.string_to_messagetext ("Failed to match fingerprint") == FPRINT_NO_MATCH);
    assert (Greeter.FPrintUtils.string_to_messagetext ("Verification timed out") == FPRINT_TIMEOUT);
    assert (Greeter.FPrintUtils.string_to_messagetext ("Login failed") == FAILED);
    assert (Greeter.FPrintUtils.string_to_messagetext ("Password:") == OTHER);
}

void test_session_manager () {
    var manager = new GreeterSessionManager.GnomeSessionManager ();
    try {
        var bus = Bus.get_sync (BusType.SESSION);
        var sender = new BusName (bus.unique_name);
        var first = manager.register_client ("gsd-color", "", sender);
        // gnome-settings-daemon registering twice gets the same client
        assert (manager.register_client ("gsd-color", "", sender) == first);
        assert (manager.register_client ("gsd-power", "", sender) != first);
        manager.unregister_client (first);
        assert (manager.register_client ("gsd-color", "", sender) != first);
        assert (manager.session_name == "pantheon" && manager.is_session_running ());
        assert (!manager.is_inhibited (4) && manager.can_shutdown ());
    } catch (Error e) {
        error ("%s", e.message);
    }
}

int main (string[] args) {
    try {
        var dir = DirUtils.make_tmp ("greeter-test-XXXXXX");
        var sessions = Path.build_filename (dir, "sessions");
        DirUtils.create (sessions, 0700);
        string[] names = { "pantheon-wayland", "plain", "hidden", "unlisted", "broken" };
        string[] bodies = {
            "Name=Pantheon\nExec=gnome-session \"--session=pantheon wayland\"\nDesktopNames=Pantheon;GNOME;\n",
            "Name=Plain\nExec=plain-session\n",
            "Name=Hidden\nExec=x\nHidden=true\n",
            // Without a Hidden line NoDisplay is never looked at (a fault in load_sessions), so this one has both
            "Name=Unlisted\nExec=x\nHidden=false\nNoDisplay=true\n",
            "Name=Broken\n"
        };
        for (int i = 0; i < names.length; i++) {
            FileUtils.set_contents (Path.build_filename (sessions, names[i] + ".desktop"), "[Desktop Entry]\n" + bodies[i]);
        }
        FileUtils.set_contents (Path.build_filename (sessions, "README"), "not a session");
        Environment.set_variable ("GREETD_SESSION_DIRS", sessions, true);

        var socket = Path.build_filename (dir, "greetd.sock");
        greetd = new FakeGreetd (socket);
        Environment.set_variable ("GREETD_SOCK", socket, true);
    } catch (Error e) {
        error ("%s", e.message);
    }

    Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);
    Test.add_func ("/greeter/sessions", test_sessions);
    Test.add_func ("/greeter/policy", test_policy);
    Test.add_func ("/greeter/sign-in", test_sign_in);
    Test.add_func ("/greeter/migration", test_migration);
    Test.add_func ("/greeter/start-session", test_start_session);
    Test.add_func ("/greeter/fingerprint", test_fingerprint_messages);
    Test.add_func ("/greeter/session-manager", test_session_manager);
    return Test.run ();
}
