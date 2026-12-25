/*
 * SPDX-License-Identifier: GPL-2.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/*
 * The greeter as a whole program: its application and window with real user cards, against a scripted greetd, a
 * stand-in PAM and, on a private bus that serves as both session and system bus, stand-ins for AccountsService,
 * Gala, Family and logind. Run once per way of starting: "greeter", "lock" or "no-users".
 */

extern string fake_pam_take ();
extern void fake_pam_say (string text, int style);
extern void fake_pam_finish (bool success);

const string ACCOUNTS = "/org/freedesktop/Accounts";

FakeGreetd greetd;
Greeter.Application app;
string dir;

struct User {
    int uid;
    string name;
    string real_name;
    bool locked;
    string session;
}

User[] users;
Mutex bus_mutex;
/* "Member arguments" of the calls that change something */
GenericArray<string> calls;
bool remote_client;
int served;

Variant user_properties (User user) {
    var properties = new VariantBuilder (VariantType.VARDICT);
    properties.add ("{sv}", "Uid", new Variant.uint64 (user.uid));
    properties.add ("{sv}", "UserName", new Variant.string (user.name));
    properties.add ("{sv}", "RealName", new Variant.string (user.real_name));
    properties.add ("{sv}", "AccountType", new Variant.int32 (0));
    properties.add ("{sv}", "Shell", new Variant.string ("/bin/bash"));
    properties.add ("{sv}", "HomeDirectory", new Variant.string ("/nonexistent/" + user.name));
    properties.add ("{sv}", "IconFile", new Variant.string ("/nonexistent/face"));
    properties.add ("{sv}", "Locked", new Variant.boolean (user.locked));
    properties.add ("{sv}", "PasswordMode", new Variant.int32 (0));
    properties.add ("{sv}", "SystemAccount", new Variant.boolean (false));
    properties.add ("{sv}", "LocalAccount", new Variant.boolean (true));
    properties.add ("{sv}", "XSession", new Variant.string (user.session));
    properties.add ("{sv}", "Session", new Variant.string (user.session));
    properties.add ("{sv}", "SessionType", new Variant.string ("wayland"));
    return properties.end ();
}

/* What elementary adds to an account: the settings the greeter copies before the user signs in */
Variant desktop_properties () {
    return new Variant.parsed (
        "{'TimeFormat': <'12h'>, 'PrefersColorScheme': <1>, 'SleepInactiveACTimeout': <1200>," +
        " 'SleepInactiveACType': <1>, 'SleepInactiveBatteryTimeout': <600>, 'SleepInactiveBatteryType': <2>}"
    );
}

Variant settings_properties () {
    return new Variant.parsed (
        "{'KeyboardLayouts': <[('xkb', 'de'), ('xkb', 'us')]>, 'ActiveKeyboardLayout': <uint32 1>," +
        " 'XkbOptions': <[('caps:escape',)]>, 'LeftHanded': <true>, 'AccelProfile': <1>," +
        " 'MouseNaturalScroll': <true>, 'MouseSpeed': <0.5>, 'TouchpadClickMethod': <1>," +
        " 'TouchpadDisableWhileTyping': <true>, 'TouchpadEdgeScrolling': <false>, 'TouchpadNaturalScroll': <true>," +
        " 'TouchpadSendEvents': <0>, 'TouchpadSpeed': <0.25>, 'TouchpadTapToClick': <true>," +
        " 'TouchpadTwoFingerScrolling': <true>, 'AccentColor': <2>, 'CursorBlink': <true>," +
        " 'CursorBlinkTime': <900>, 'CursorBlinkTimeout': <9>, 'CursorSize': <48>, 'LocatePointer': <true>," +
        " 'TextScalingFactor': <1.0>, 'PictureOptions': <0>, 'PrimaryColor': <'#336699'>," +
        " 'DocumentFontName': <'Inter 10'>, 'FontName': <'Inter 9'>, 'MonospaceFontName': <'Mono 10'>," +
        " 'OrientationLock': <true>, 'WingpanelUseTransparency': <true>, 'WingpanelShowPercentage': <true>," +
        " 'LastCoordinates': <(52.5, 13.4)>, 'PreferDarkSchedule': <2>, 'PreferDarkScheduleFrom': <20.0>," +
        " 'PreferDarkScheduleTo': <6.0>, 'NightLightEnabled': <true>, 'NightLightScheduleAutomatic': <false>," +
        " 'NightLightScheduleFrom': <21.0>, 'NightLightScheduleTo': <7.0>, 'NightLightTemperature': <uint32 4000>}"
    );
}

DBusMessage? serve (DBusConnection connection, owned DBusMessage message, bool incoming) {
    if (!incoming || message.get_message_type () != DBusMessageType.METHOD_CALL) {
        return message;
    }

    unowned var member = message.get_member ();
    unowned var path = message.get_path ();
    var body = message.get_body ();
    DBusMessage reply = new DBusMessage.method_reply (message);
    bus_mutex.lock ();
    if (member == "ListCachedUsers") {
        string[] paths = {};
        foreach (var user in users) {
            paths += "%s/User%d".printf (ACCOUNTS, user.uid);
        }
        reply.set_body (new Variant.tuple ({ new Variant.objv (paths) }));
    } else if (member == "FindUserByName" || member == "FindUserById") {
        var wanted = body.get_child_value (0);
        string found = "";
        foreach (var user in users) {
            if (member == "FindUserByName" ? user.name == wanted.get_string () : user.uid == wanted.get_int64 ()) {
                found = "%s/User%d".printf (ACCOUNTS, user.uid);
            }
        }
        /* Granite asks about whoever runs this, who need not be in the list */
        reply.set_body (new Variant ("(o)", found != "" ? found : ACCOUNTS + "/User0"));
    } else if (member == "GetAll" && path.has_prefix (ACCOUNTS)) {
        var iface = body.get_child_value (0).get_string ();
        Variant properties = new Variant.parsed ("@a{sv} {}");
        foreach (var user in users) {
            if (path == "%s/User%d".printf (ACCOUNTS, user.uid) && iface == "org.freedesktop.Accounts.User") {
                properties = user_properties (user);
            }
        }
        if (iface == "io.elementary.pantheon.AccountsService") {
            properties = desktop_properties ();
        } else if (iface == "io.elementary.SettingsDaemon.AccountsService") {
            properties = settings_properties ();
        }
        reply.set_body (new Variant.tuple ({ properties }));
    } else if (member == "GetRemoteDesktopClient") {
        reply.set_body (new Variant ("(b)", remote_client));
    } else if (member == "GetCapsLockState" || member == "GetNumLockState") {
        reply.set_body (new Variant ("(b)", false));
    } else if (member == "GetTimeStatus") {
        reply.set_body (new Variant ("(s)", """{"allowed":true}"""));
    } else if (member == "ListSessions") {
        reply.set_body (new Variant.parsed (
            "([('1', uint32 1000, %s, '', objectpath '/org/freedesktop/login1/session/ssh')," +
            "  ('2', uint32 1000, %s, 'seat0', objectpath '/org/freedesktop/login1/session/seat')],)",
            Environment.get_user_name (), Environment.get_user_name ()
        ));
    } else if (member == "Prepare" || member == "FinishGreeter" || member == "Unlock" || member == "SetXSession" ||
               member == "SetSession" || member == "SetSessionType") {
        calls.add ("%s %s%s".printf (member, path, body != null ? " " + body.print (false) : ""));
        if (member == "Prepare") {
            reply.set_body (new Variant ("(b)", true));
        }
    } else {
        reply = new DBusMessage.method_error_literal (message, "org.freedesktop.DBus.Error.UnknownMethod", member);
    }
    bus_mutex.unlock ();

    try {
        connection.send_message (reply, DBusSendMessageFlags.NONE, null);
    } catch (Error e) {
        warning ("%s", e.message);
    }
    return null;
}

/* The services answer from their own thread, as the greeter calls them synchronously */
void* serve_bus () {
    var context = new MainContext ();
    context.push_thread_default ();
    try {
        var connection = new DBusConnection.for_address_sync (
            Environment.get_variable ("DBUS_SESSION_BUS_ADDRESS"),
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
        connection.add_filter (serve);
        foreach (var name in new string[] {
            "org.freedesktop.Accounts", "org.freedesktop.login1", "com.oculusdesktop.Family1",
            "com.oculusdesktop.gala.Afterimage", "com.oculusdesktop.gala",
            "com.oculusdesktop.gala.DesktopIntegration"
        }) {
            connection.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                "RequestName", new Variant ("(su)", name, 0), null, DBusCallFlags.NONE, -1);
        }
        AtomicInt.set (ref served, 1);
        new MainLoop (context).run ();
    } catch (Error e) {
        error ("%s", e.message);
    }
    return null;
}

string called () {
    bus_mutex.lock ();
    var text = string.joinv ("\n", calls.data);
    calls.remove_range (0, calls.length);
    bus_mutex.unlock ();
    return text;
}

delegate bool Condition ();

void wait_until (Condition condition) {
    var timer = new Timer ();
    while (!condition ()) {
        assert_cmpfloat (timer.elapsed (), CompareOperator.LT, 15);
        if (!MainContext.default ().iteration (false)) {
            Thread.usleep (2000);
        }
    }
}

void run_for (uint milliseconds) {
    var deadline = get_monotonic_time () + milliseconds * 1000;
    wait_until (() => get_monotonic_time () > deadline);
}

void collect (Gtk.Widget root, Type type, GenericArray<Gtk.Widget> into) {
    if (root.get_type ().is_a (type)) {
        into.add (root);
    }
    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) {
        collect (child, type, into);
    }
}

GenericArray<Gtk.Widget> all (Gtk.Widget root, Type type) {
    var found = new GenericArray<Gtk.Widget> ();
    collect (root, type, found);
    return found;
}

bool shown (Gtk.Widget widget, Gtk.Widget root) {
    for (Gtk.Widget? w = widget; w != null && w != root; w = w.get_parent ()) {
        if (!w.visible || !w.get_child_visible ()) {
            return false;
        }
    }
    return true;
}

bool says (Gtk.Widget root, string part) {
    var labels = all (root, typeof (Gtk.Label));
    foreach (unowned var label in labels.data) {
        if (part in ((Gtk.Label) label).label && shown (label, root)) {
            return true;
        }
    }
    return false;
}

Greeter.MainWindow window () {
    return (Greeter.MainWindow) app.active_window;
}

Greeter.UserCard card (string name) {
    var cards = all (window (), typeof (Greeter.UserCard));
    foreach (unowned var widget in cards.data) {
        if (((Greeter.UserCard) widget).user.user_name == name) {
            return (Greeter.UserCard) widget;
        }
    }
    error ("no card for %s", name);
}

Greeter.PasswordEntry password_of (Gtk.Widget of) {
    var entries = all (of, typeof (Greeter.PasswordEntry));
    return (Greeter.PasswordEntry) entries[0];
}

string selected_session () {
    return app.get_action_state ("select-session").get_string ();
}

/* The requests greetd had since last asked, one a line */
string asked () {
    return string.joinv ("\n", greetd.take ());
}

void start_application () {
    app = new Greeter.Application ();
    try {
        app.register ();
    } catch (Error e) {
        error ("%s", e.message);
    }
    app.activate ();
}

Variant portal (string method, Variant parameters) {
    Variant? reply = null;
    Error? problem = null;
    var done = false;
    app.get_dbus_connection ().call.begin (
        "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Settings",
        method, parameters, null, DBusCallFlags.NONE, -1, null, (obj, res) => {
            try {
                reply = app.get_dbus_connection ().call.end (res);
            } catch (Error e) {
                problem = e;
            }
            done = true;
        });
    wait_until (() => done);
    return reply ?? new Variant.string (problem.message);
}

void test_user_list () {
    wait_until (() => all (window (), typeof (Greeter.UserCard)).length == 2);
    /*
     * The first card may start authenticating as soon as it is there: the carousel does not always say that it is
     * on it. Either way, choosing another card must start theirs.
     */
    run_for (1000);
    var sent = asked ();
    var first_started = """{"type":"create_session","username":"pat"}""" in sent;
    if (first_started) {
        greetd.expect ("""{"type":"success"}""");
        greetd.expect (secret ("Password:"));
    }
    var carousels = all (window (), typeof (Adw.Carousel));
    ((Adw.Carousel) carousels[0]).scroll_to (card ("sam"), false);
    wait_until (() => {
        sent += asked ();
        return """{"type":"create_session","username":"sam"}""" in sent;
    });
    assert_true (first_started == ("cancel_session" in sent));
    var sam = card ("sam");
    wait_until (() => window ().has_css_class ("initialized"));

    /* Their settings are in place before they type anything */
    var keyboard = new Settings ("org.gnome.desktop.input-sources");
    assert_cmpstr (keyboard.get_value ("sources").print (false), CompareOperator.EQ, "[('xkb', 'de'), ('xkb', 'us')]");
    assert_true (keyboard.get_uint ("current") == 1);
    var mouse = new Settings ("org.gnome.desktop.peripherals.mouse");
    assert_true (mouse.get_boolean ("left-handed"));
    assert_cmpfloat (mouse.get_double ("speed"), CompareOperator.EQ, 0.5);
    var interface_settings = new Settings ("org.gnome.desktop.interface");
    assert_cmpstr (interface_settings.get_string ("gtk-theme"), CompareOperator.EQ, "io.elementary.stylesheet.orange");
    assert_cmpint (interface_settings.get_int ("cursor-size"), CompareOperator.EQ, 48);
    var power = new Settings ("org.gnome.settings-daemon.plugins.power");
    assert_cmpint (power.get_int ("sleep-inactive-ac-timeout"), CompareOperator.EQ, 1200);
    var light = new Settings ("org.gnome.settings-daemon.plugins.color");
    assert_true (light.get_uint ("night-light-temperature") == 4000);
    assert_true (new Settings ("io.elementary.desktop.wingpanel").get_boolean ("use-transparency"));
    assert_false (sam.is_24h);

    /* The greeter is the portal that other programs ask about dark style */
    assert_cmpstr (
        portal ("Read", new Variant ("(ss)", "org.freedesktop.appearance", "color-scheme")).print (false),
        CompareOperator.EQ, "(<uint32 1>,)"
    );
    assert_true ("'color-scheme': <uint32 1>" in portal ("ReadAll", new Variant.parsed ("(['org.freedesktop.*'],)")).print (false));
    assert_true ("Requested setting not found" in portal ("Read", new Variant ("(ss)", "x", "y")).get_string ());
    assert_true (Gtk.Settings.get_default ().gtk_application_prefer_dark_theme);
}

void test_arrows_and_disabled_account () {
    var sam = card ("sam");
    var pat = card ("pat");
    asked ();
    /* Each change of card gives up one attempt and starts the next */
    greetd.expect ("""{"type":"success"}""");
    greetd.expect (secret ("Password:"));
    sam.go_left ();
    wait_until (() => says (pat, "Account disabled"));
    /* The attempt for the card left behind is given up */
    var sent = "";
    wait_until (() => {
        sent += asked ();
        return "cancel_session" in sent && """"username":"pat"""" in sent;
    });
    assert_cmpstr (selected_session (), CompareOperator.EQ, "plain");
    run_for (400);
    greetd.expect ("""{"type":"success"}""");
    greetd.expect (secret ("Password:"));
    pat.go_right ();
    wait_until (() => selected_session () == "pantheon-wayland");
    run_for (600);
}

void test_wrong_password () {
    var sam = card ("sam");
    var password = password_of (sam);
    asked ();
    /* The attempt that was started when the card was chosen asks for the password */
    greetd.expect ("""{"type":"success"}""");
    greetd.expect (secret ("Password:"));
    card ("sam").start_authentication ("sam");
    asked ();
    greetd.expect (info ("Password incorrect"));
    greetd.expect ("""{"type":"error","error_type":"auth_error","description":"pam: denied"}""");
    greetd.expect ("""{"type":"success"}""");
    greetd.expect (secret ("Password:"));
    Test.expect_message (null, LogLevelFlags.LEVEL_WARNING, "*greetd: pam: denied");
    password.text = "wrong";
    password.activate ();
    Test.assert_expected_messages ();
    assert_true ("\"response\":\"wrong\"" in asked ());
    assert_true (password.has_css_class (Granite.CssClass.ERROR));
    wait_until (() => !sam.connecting);
    /* A plain wrong password needs no words */
    assert_false (says (sam, "Password incorrect"));

    /* Asking again after an answer, with a reason worth reading */
    greetd.expect ("""{"type":"auth_message","auth_message_type":"error","auth_message":"Too many tries"}""");
    greetd.expect (secret ("Password:"));
    password.text = "again";
    password.activate ();
    wait_until (() => says (sam, "Too many tries") && !sam.connecting);
    asked ();
}

void test_migration () {
    var sam = card ("sam");
    var password = password_of (sam);
    greetd.expect (info ("oculus-home-migrate:state resuming"));
    greetd.expect (info ("oculus-home-migrate:progress 50 200"));
    greetd.expect ("""{"type":"auth_message","auth_message_type":"visible","auth_message":"oculus-home-migrate?:space 5"}""");
    password.text = "right";
    password.activate ();
    wait_until (() => says (sam, "Sign In Without Migrating"));
    asked ();

    /* The migration stops, and its screen stays up for the reason */
    greetd.expect (info ("oculus-home-migrate:failed The disk reported an error"));
    greetd.expect ("""{"type":"error","error_type":"auth_error","description":"stopped"}""");
    greetd.expect ("""{"type":"success"}""");
    greetd.expect (secret ("Password:"));
    Test.expect_message (null, LogLevelFlags.LEVEL_WARNING, "*greetd: stopped");
    var buttons = all (sam, typeof (Gtk.Button));
    foreach (unowned var button in buttons.data) {
        if (((Gtk.Button) button).label == "Sign In Without Migrating") {
            ((Gtk.Button) button).clicked ();
        }
    }
    wait_until (() => says (sam, "The disk reported an error") && !sam.connecting);
    Test.assert_expected_messages ();
    assert_true ("\"response\":\"skip\"" in asked ());

    buttons = all (sam, typeof (Gtk.Button));
    foreach (unowned var button in buttons.data) {
        if (((Gtk.Button) button).label == "Try Again" && shown (button, sam)) {
            ((Gtk.Button) button).clicked ();
        }
    }
    wait_until (() => !says (sam, "The disk reported an error"));
}

void test_refused_session_start () {
    var sam = card ("sam");
    var password = password_of (sam);
    greetd.expect ("""{"type":"success"}""");
    greetd.expect ("""{"type":"error","error_type":"error","description":"no seat"}""");
    called ();
    password.text = "right";
    password.activate ();

    Granite.MessageDialog? dialog = null;
    wait_until (() => {
        foreach (unowned var toplevel in Gtk.Window.list_toplevels ()) {
            if (toplevel is Granite.MessageDialog && toplevel.visible) {
                dialog = (Granite.MessageDialog) toplevel;
            }
        }
        return dialog != null;
    });
    assert_cmpstr (dialog.primary_text, CompareOperator.EQ, "Unable to Log In");
    assert_false (window ().has_css_class ("leaving"));
    dialog.response (Gtk.ResponseType.CLOSE);
    var changes = called ();
    assert_true ("Prepare /com/oculusdesktop/gala/Afterimage" in changes);
    assert_false ("FinishGreeter" in changes);
    asked ();
}

void test_sign_in () {
    var sam = card ("sam");
    greetd.expect ("""{"type":"success"}""");
    greetd.expect (secret ("Password:"));
    sam.start_authentication ("sam");
    asked ();
    var password = password_of (sam);
    sam.connecting = false;
    password.text = "right";
    var changes = "";
    called ();
    password.activate ();
    wait_until (() => {
        changes += called () + "\n";
        return "FinishGreeter" in changes;
    });
    var sent = asked ();
    assert_true ("\"type\":\"start_session\"" in sent);
    assert_true ("gnome-session" in sent);
    assert_true ("XDG_SESSION_DESKTOP=pantheon" in sent);
    assert_true (window ().has_css_class ("leaving"));
    var saved = new Settings ("io.elementary.greeter");
    assert_cmpstr (saved.get_string ("last-user"), CompareOperator.EQ, "sam");
    assert_cmpstr (saved.get_string ("last-session-type"), CompareOperator.EQ, "pantheon-wayland");
    assert_true ("%s/User1002".printf (ACCOUNTS) in changes);
}

void test_manual_login () {
    Gtk.ToggleButton? manual = null;
    var toggles = all (window (), typeof (Gtk.ToggleButton));
    foreach (unowned var toggle in toggles.data) {
        if (((Gtk.ToggleButton) toggle).label == "Manual Login…") {
            manual = (Gtk.ToggleButton) toggle;
        }
    }
    assert_nonnull (manual);
    asked ();
    manual.active = true;
    var cards = all (window (), typeof (Greeter.ManualCard));
    var manual_card = (Greeter.ManualCard) cards[0];
    var entries = all (manual_card, typeof (Gtk.Entry));
    var username = (Gtk.Entry) entries[0];

    /* A name greetd asks about again is wrong; one it wants a password for is not */
    greetd.expect ("""{"type":"auth_message","auth_message_type":"visible","auth_message":"Login:"}""");
    username.text = "nobody";
    manual_card.start_authentication ("nobody");
    assert_cmpstr (username.text, CompareOperator.EQ, "");
    assert_true (username.has_css_class (Granite.CssClass.ERROR));
    greetd.expect ("""{"type":"success"}""");
    greetd.expect (secret ("Password:"));
    manual_card.start_authentication ("sam");
    var sent = asked ();
    assert_true ("cancel_session" in sent);
    assert_true (""""username":"sam"""" in sent);

    manual.active = false;
    wait_until (() => """"username":"sam"""" in asked ());
}

void test_lock () {
    var me = Environment.get_user_name ();
    wait_until (() => all (window (), typeof (Greeter.UserCard)).length > 0);
    /* Only the user whose session is locked, and no way to sign in as another */
    assert_cmpint (all (window (), typeof (Greeter.UserCard)).length, CompareOperator.EQ, 1);
    var mine = card (me);
    var started = "";
    wait_until (() => {
        started += fake_pam_take ();
        return "start " in started;
    });
    /* A remote desktop client can type into this screen: no PIN for it */
    assert_true ("start pantheon-screenlock-remote %s".printf (me) in started);

    fake_pam_say ("Place your finger on the fingerprint reader", 2);
    assert_true (mine.use_fingerprint);
    fake_pam_say ("Verification timed out", 3);
    assert_false (mine.use_fingerprint);
    fake_pam_say ("Password:", 0);
    var password = password_of (mine);
    password.text = "wrong";
    password.activate ();
    assert_true ("respond wrong" in fake_pam_take ());

    remote_client = false;
    fake_pam_finish (false);
    /* It starts over, now with the local service */
    assert_true ("start pantheon-screenlock %s".printf (me) in fake_pam_take ());
    wait_until (() => !mine.connecting);
    fake_pam_say ("Login:", 1);

    fake_pam_say ("Password:", 0);
    password.text = "right";
    password.activate ();
    called ();
    fake_pam_finish (true);
    assert_true ("Unlock /org/freedesktop/login1/session/seat" in called ());
}

void test_no_users () {
    var marker = Path.build_filename (dir, "initial-setup-ran");
    wait_until (() => FileUtils.test (marker, FileTest.EXISTS));
    assert_cmpint (all (window (), typeof (Greeter.UserCard)).length, CompareOperator.EQ, 0);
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
        debug ("Left behind: %s", e.message);
    }
}

/* Never released: its watcher ends the daemon with this process */
TestDBus bus_daemon;

int main (string[] args) {
    unowned string mode = args[1];
    var schemas = args[2];
    unowned string[] program = args[0:1];
    Test.init (ref program);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);

    /* The greeter would talk to these if they were there */
    foreach (var socket in new string[] { "/run/oculus-encrypt-offer.sock", "/run/oculus-pin.sock" }) {
        if (FileUtils.test (socket, FileTest.EXISTS)) {
            return 77;
        }
    }
    if (Environment.find_program_in_path ("dbus-daemon") == null) {
        return 77;
    }

    /* The bus starts before GTK, as GTestDBus's watcher must not inherit its drivers; it clears the display */
    var display = Environment.get_variable ("DISPLAY");
    bus_daemon = new TestDBus (TestDBusFlags.NONE);
    bus_daemon.up ();
    if (display != null) {
        Environment.set_variable ("DISPLAY", display, true);
    }
    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", bus_daemon.get_bus_address (), true);
    Environment.set_variable ("GSETTINGS_SCHEMA_DIR", schemas, true);
    Environment.unset_variable ("XDG_SESSION_ID");

    try {
        dir = DirUtils.make_tmp ("greeter-window-XXXXXX");
        var sessions = Path.build_filename (dir, "sessions");
        DirUtils.create (sessions, 0700);
        FileUtils.set_contents (sessions + "/pantheon-wayland.desktop",
                                "[Desktop Entry]\nName=Pantheon\nExec=gnome-session\nDesktopNames=Pantheon;\n");
        FileUtils.set_contents (sessions + "/plain.desktop", "[Desktop Entry]\nName=Plain\nExec=plain-session\n");
        Environment.set_variable ("GREETD_SESSION_DIRS", sessions, true);
        var socket = Path.build_filename (dir, "greetd.sock");
        greetd = new FakeGreetd (socket);
        Environment.set_variable ("GREETD_SOCK", socket, true);

        FileUtils.set_contents (dir + "/com.oculusdesktop.initial-setup",
                                "#!/bin/sh\n: > '%s/initial-setup-ran'\n".printf (dir));
        FileUtils.chmod (dir + "/com.oculusdesktop.initial-setup", 0755);
        Environment.set_variable ("PATH", dir + ":" + Environment.get_variable ("PATH"), true);
        Environment.set_variable ("XDG_DATA_HOME", dir + "/data", true);
    } catch (Error e) {
        error ("%s", e.message);
    }

    if (!Gtk.init_check ()) {
        return 77;
    }

    calls = new GenericArray<string> ();
    var me = Environment.get_user_name ();
    if (mode == "greeter") {
        users = { { 1001, "pat", "Pat", true, "plain" }, { 1002, "sam", "Sam", false, "pantheon-wayland" } };
    } else if (mode == "lock") {
        users = { { 1001, "pat", "Pat", false, "plain" }, { 1002, me, "Me", false, "pantheon-wayland" } };
        Greeter.Application.lock_mode = true;
        remote_client = true;
    } else {
        users = {};
    }
    new Thread<void*> ("services", serve_bus);
    while (AtomicInt.get (ref served) == 0) {
        Thread.usleep (1000);
    }

    new Settings ("io.elementary.greeter").set_string ("last-user", "sam");
    if (mode == "greeter") {
        greetd.expect (secret ("Password:"));
    }
    start_application ();

    if (mode == "greeter") {
        Test.add_func ("/window/user-list", test_user_list);
        Test.add_func ("/window/arrows-and-disabled-account", test_arrows_and_disabled_account);
        Test.add_func ("/window/wrong-password", test_wrong_password);
        Test.add_func ("/window/migration", test_migration);
        Test.add_func ("/window/refused-session-start", test_refused_session_start);
        Test.add_func ("/window/sign-in", test_sign_in);
        Test.add_func ("/window/manual-login", test_manual_login);
    } else if (mode == "lock") {
        Test.add_func ("/window/lock", test_lock);
    } else {
        Test.add_func ("/window/no-users", test_no_users);
    }
    var status = Test.run ();
    remove_tree (File.new_for_path (dir));
    return status;
}
