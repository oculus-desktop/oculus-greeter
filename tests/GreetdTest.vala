/*
 * SPDX-License-Identifier: GPL-2.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

// The greetd client against a scripted greetd on a socket, session files from a folder of the test's own, the
// fingerprint messages and the stand-in session manager.

FakeGreetd greetd;
/* The case's own folder, with its session files and greetd's socket */
string dir;

void greetd_up () {
    try {
        dir = DirUtils.make_tmp ("greeter-test-XXXXXX");
        var sessions = Path.build_filename (dir, "sessions");
        DirUtils.create (sessions, 0700);
        string[] names = { "pantheon-wayland", "plain", "hidden", "unlisted", "broken" };
        string[] bodies = {
            "Name=Pantheon\nExec=gnome-session \"--session=pantheon wayland\"\nDesktopNames=Pantheon;GNOME;\n",
            "Name=Plain\nExec=plain-session\n",
            "Name=Hidden\nExec=x\nHidden=true\n",
            "Name=Unlisted\nExec=x\nNoDisplay=true\n",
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
}

void greetd_down () {
    // GLib also calls this for a case it frees without having run it (-p, a subprocess)
    if (greetd == null) {
        return;
    }

    greetd.stop ();
    greetd = null;
    remove_tree (File.new_for_path (dir));
}

void remove_tree (File file) {
    try {
        if (file.query_file_type (FileQueryInfoFlags.NOFOLLOW_SYMLINKS) == FileType.DIRECTORY) {
            var children = file.enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
            FileInfo? info;
            while ((info = children.next_file ()) != null) {
                remove_tree (file.get_child (info.get_name ()));
            }
        }
        file.delete ();
    } catch (Error e) {
        error ("%s", e.message);
    }
}

void test_sessions () {
    var client = new Greeter.GreetdClient (null);
    var found = new HashTable<string, Greeter.SessionInfo> (str_hash, str_equal);
    foreach (unowned var session in client.get_sessions ()) {
        found[session.key] = session;
    }
    // Hidden, unlisted and broken session files are left out
    assert_true (found.size () == 2);
    var pantheon = found["pantheon-wayland"];
    assert_cmpstr (pantheon.name, CompareOperator.EQ, "Pantheon");
    assert_cmpstr (pantheon.desktop_names, CompareOperator.EQ, "Pantheon:GNOME");
    assert_cmpstr (string.joinv ("|", pantheon.argv), CompareOperator.EQ, "gnome-session|--session=pantheon wayland");
    assert_cmpstr (found["plain"].desktop_names, CompareOperator.EQ, "");
}

void test_policy () {
    var conf = new KeyFile ();
    conf.set_boolean ("greeter", "show-manual-login", true);
    var client = new Greeter.GreetdClient (conf);
    assert_true (client.show_manual_login_hint);
    assert_false (client.hide_users_hint);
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
        assert_true (client.in_authentication);
        assert_true (client.was_prompted);
        assert_false (client.was_answered);
        assert_cmpstr (messages[0], CompareOperator.EQ, "info Welcome");
        assert_cmpstr (messages[1], CompareOperator.EQ, "error Reader busy");
        assert_cmpstr (prompts[0], CompareOperator.EQ, "secret Password:");
        var asked = greetd.take ();
        assert_cmpstr (asked[0], CompareOperator.EQ, """{"type":"create_session","username":"sam"}""");
        // Messages are acknowledged so that the conversation goes on
        assert_cmpint (asked.length, CompareOperator.EQ, 3);
        assert_cmpstr (asked[1], CompareOperator.EQ, """{"type":"post_auth_message_response"}""");

        greetd.expect ("""{"type":"success"}""");
        client.respond ("hunter2");
        assert_true (client.is_authenticated);
        assert_false (client.in_authentication);
        assert_true (client.was_answered);
        assert_cmpint (completed, CompareOperator.EQ, 1);
        assert_cmpstr (greetd.take ()[0], CompareOperator.EQ, """{"type":"post_auth_message_response","response":"hunter2"}""");

        // Refused: the session is cancelled so another can be made
        greetd.expect ("""{"type":"auth_message","auth_message_type":"visible","auth_message":"Name:"}""");
        client.authenticate ("sam");
        assert_cmpstr (prompts[1], CompareOperator.EQ, "question Name:");
        greetd.expect ("""{"type":"error","description":"nope"}""");
        client.respond ("wrong");
        assert_false (client.is_authenticated);
        assert_false (client.in_authentication);
        assert_cmpint (completed, CompareOperator.EQ, 2);
        asked = greetd.take ();
        assert_cmpstr (asked[asked.length - 1], CompareOperator.EQ, """{"type":"cancel_session"}""");

        // Starting another attempt drops the one under way
        greetd.expect (secret ("Password:"));
        client.authenticate ("sam");
        greetd.take ();
        greetd.expect ("""{"type":"success"}""");
        greetd.expect (secret ("Password:"));
        client.authenticate ("alex");
        asked = greetd.take ();
        assert_cmpstr (asked[0], CompareOperator.EQ, """{"type":"cancel_session"}""");
        assert_true ("alex" in asked[1]);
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
        assert_cmpstr (states[0], CompareOperator.EQ, "state starting");
        assert_cmpstr (states[1], CompareOperator.EQ, "progress 1 4");
        assert_cmpstr (states[2], CompareOperator.EQ, "ask battery");
        assert_true (client.migrating);
        greetd.take ();

        // Nothing else may be sent over the conversation meanwhile
        client.cancel_authentication ();
        assert_true (client.in_authentication);
        assert_cmpint (greetd.take ().length, CompareOperator.EQ, 0);

        // The migration gives up and sign-in carries on the usual way
        greetd.expect (secret ("Password:"));
        client.answer_migration.begin ("skip");
        loop.run ();
        assert_cmpstr (states[states.length - 1], CompareOperator.EQ, "done");
        assert_false (client.migrating);
        assert_cmpstr (greetd.take ()[0], CompareOperator.EQ, """{"type":"post_auth_message_response","response":"skip"}""");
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
        assert_true ("\"cmd\":[\"gnome-session\",\"--session=pantheon wayland\"]" in request);
        assert_true ("\"XDG_CURRENT_DESKTOP=Pantheon:GNOME\"" in request);
        assert_true ("\"XDG_SESSION_DESKTOP=pantheon\"" in request);

        greetd.expect ("""{"type":"success"}""");
        client.start_session_sync ("plain");
        request = greetd.take ()[0];
        assert_false ("XDG_CURRENT_DESKTOP" in request);
        assert_true ("\"XDG_SESSION_DESKTOP=plain\"" in request);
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
    assert_cmpstr (problem, CompareOperator.EQ, "no seat");
    greetd.take ();
    try {
        client.start_session_sync ("removed-by-an-update");
    } catch (Error e) {
        problem = e.message;
    }
    assert_true ("removed-by-an-update" in problem);
    assert_cmpint (greetd.take ().length, CompareOperator.EQ, 0);
}

void test_fingerprint_messages () {
    assert_cmpint (Greeter.FPrintUtils.string_to_messagetext ("Place your finger on the fingerprint reader"), CompareOperator.EQ, Greeter.FPrintUtils.MessageText.FPRINT_PLACE);
    assert_cmpint (Greeter.FPrintUtils.string_to_messagetext ("Swipe your right thumb across the fingerprint reader"), CompareOperator.EQ, Greeter.FPrintUtils.MessageText.FPRINT_SWIPE);
    assert_cmpint (Greeter.FPrintUtils.string_to_messagetext ("Failed to match fingerprint"), CompareOperator.EQ, Greeter.FPrintUtils.MessageText.FPRINT_NO_MATCH);
    assert_cmpint (Greeter.FPrintUtils.string_to_messagetext ("Verification timed out"), CompareOperator.EQ, Greeter.FPrintUtils.MessageText.FPRINT_TIMEOUT);
    assert_cmpint (Greeter.FPrintUtils.string_to_messagetext ("Login failed"), CompareOperator.EQ, Greeter.FPrintUtils.MessageText.FAILED);
    assert_cmpint (Greeter.FPrintUtils.string_to_messagetext ("Password:"), CompareOperator.EQ, Greeter.FPrintUtils.MessageText.OTHER);
}

/* Never released: its watcher ends the daemon with this process */
TestDBus bus_daemon;

void test_session_manager () {
    if (Environment.find_program_in_path ("dbus-daemon") == null) {
        Test.skip ("no dbus-daemon");
        return;
    }
    // A bus of this test's own, so that it runs where there is no session
    bus_daemon = new TestDBus (TestDBusFlags.NONE);
    bus_daemon.up ();
    var manager = new GreeterSessionManager.GnomeSessionManager ();
    try {
        var bus = Bus.get_sync (BusType.SESSION);
        var sender = new BusName (bus.unique_name);
        var first = manager.register_client ("gsd-color", "", sender);
        // gnome-settings-daemon registering twice gets the same client
        assert_cmpstr (manager.register_client ("gsd-color", "", sender), CompareOperator.EQ, first);
        assert_cmpstr (manager.register_client ("gsd-power", "", sender), CompareOperator.NE, first);
        manager.unregister_client (first);
        assert_cmpstr (manager.register_client ("gsd-color", "", sender), CompareOperator.NE, first);
        assert_cmpstr (manager.session_name, CompareOperator.EQ, "pantheon");
        assert_true (manager.is_session_running ());
        assert_false (manager.is_inhibited (4));
        assert_true (manager.can_shutdown ());
    } catch (Error e) {
        error ("%s", e.message);
    }
}

int main (string[] args) {
    Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);
    var greeter = new TestSuite ("greeter");
    greeter.add (new TestCase ("sessions", greetd_up, test_sessions, greetd_down));
    greeter.add (new TestCase ("policy", greetd_up, test_policy, greetd_down));
    greeter.add (new TestCase ("sign-in", greetd_up, test_sign_in, greetd_down));
    greeter.add (new TestCase ("migration", greetd_up, test_migration, greetd_down));
    greeter.add (new TestCase ("start-session", greetd_up, test_start_session, greetd_down));
    TestSuite.get_root ().add_suite ((owned) greeter);
    Test.add_func ("/greeter/fingerprint", test_fingerprint_messages);
    Test.add_func ("/greeter/session-manager", test_session_manager);
    return Test.run ();
}
