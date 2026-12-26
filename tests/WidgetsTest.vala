/*
 * SPDX-License-Identifier: GPL-2.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

// The greeter's cards and views, driven, with stand-ins for Gala's lock keys and Family's screen time on a private
// bus of this process's own. Nothing is sent to the real encryption service.

[DBus (name = "com.oculusdesktop.gala.DesktopIntegration")]
public class FakeGala : Object {
    public signal void caps_lock_state_changed ();
    public signal void num_lock_state_changed ();
    internal int caps = 0;
    internal int num = 0;

    public bool get_caps_lock_state () throws GLib.Error {
        return AtomicInt.get (ref caps) != 0;
    }

    public bool get_num_lock_state () throws GLib.Error {
        return AtomicInt.get (ref num) != 0;
    }
}

[DBus (name = "com.oculusdesktop.Family1")]
public class FakeFamily : Object {
    internal Mutex mutex = Mutex ();
    internal bool allowed = true;
    internal bool can_ask = true;
    internal string request = "";
    internal int asked_minutes = -1;

    public string get_time_status (string user) throws GLib.Error {
        mutex.lock ();
        var json = """{"allowed":%s,"reason":"bedtime for %s","request":"%s","can-ask":%s}"""
            .printf (allowed.to_string (), user, request, can_ask.to_string ());
        mutex.unlock ();
        return json;
    }

    public void ask_time (string user, int minutes) throws GLib.Error {
        mutex.lock ();
        asked_minutes = minutes;
        request = "waiting";
        mutex.unlock ();
    }
}

FakeGala gala;
FakeFamily family;
int services_ready = 0;

void* serve () {
    var context = new MainContext ();
    context.push_thread_default ();
    try {
        var connection = new DBusConnection.for_address_sync (
            Environment.get_variable ("DBUS_SESSION_BUS_ADDRESS"),
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
        connection.register_object ("/com/oculusdesktop/gala/DesktopIntegration", gala);
        connection.register_object ("/com/oculusdesktop/Family1", family);
        foreach (var name in new string[] { "com.oculusdesktop.gala.DesktopIntegration", "com.oculusdesktop.Family1" }) {
            connection.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                "RequestName", new Variant ("(su)", name, 0), null, DBusCallFlags.NONE, -1);
        }
        AtomicInt.set (ref services_ready, 1);
        new MainLoop (context).run ();
    } catch (Error e) {
        error ("%s", e.message);
    }
    return null;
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
        if (!w.visible) {
            return false;
        }
    }
    return true;
}

// Whether a label that nothing hides holds these words
bool says (Gtk.Widget root, string part) {
    var labels = all (root, typeof (Gtk.Label));
    foreach (unowned var label in labels.data) {
        if (part in ((Gtk.Label) label).label && shown (label, root)) {
            return true;
        }
    }
    return false;
}

// The button with these words, on the page being shown
Gtk.Button button (Gtk.Widget root, string text) {
    var buttons = all (root, typeof (Gtk.Button));
    foreach (unowned var widget in buttons.data) {
        if (((Gtk.Button) widget).label == text && shown (widget, root)) {
            var page = widget;
            while (page.get_parent () != null && !(page.get_parent () is Gtk.Stack)) {
                page = page.get_parent ();
            }
            var stack = page.get_parent () as Gtk.Stack;
            if (stack == null || stack.visible_child == page) {
                return (Gtk.Button) widget;
            }
        }
    }
    error ("no button “%s”", text);
}

/* A window for each case to show its widget in, closed again afterwards */
Gtk.Window window;

void window_up () {
    window = new Gtk.Window () {
        default_width = 600,
        default_height = 700
    };
}

void window_down () {
    // GLib also calls this for a case it frees without having run it (-p, a subprocess)
    if (window == null) {
        return;
    }

    window.destroy ();
    window = null;
}

void present (Gtk.Widget child) {
    window.child = child;
    window.present ();
}

void test_migration_view () {
    var view = new Greeter.MigrationView ();
    var answers = new GenericArray<string> ();
    var dismissed = false;
    view.answered.connect ((answer) => answers.add (answer));
    view.dismissed.connect (() => dismissed = true);
    present (view);
    var bars = all (view, typeof (Gtk.ProgressBar));
    var bar = (Gtk.ProgressBar) bars[0];

    view.update ("state resuming");
    assert_true (says (view, "Picking up where it left off."));
    assert_true (says (view, "Getting ready…"));
    assert_false (bar.show_text);
    wait_until (() => bar.pulse_step > 0);
    view.update ("state finishing");
    assert_true (says (view, "Finishing up…"));

    view.update ("progress 50 200");
    assert_cmpfloat (bar.fraction, CompareOperator.EQ, 0.25);
    assert_cmpstr (bar.text, CompareOperator.EQ, "25%");
    assert_true (bar.show_text);
    assert_true (says (view, "%s of %s".printf (format_size (50), format_size (200))));
    // A total not known yet changes nothing
    view.update ("progress 3 0");
    assert_cmpfloat (bar.fraction, CompareOperator.EQ, 0.25);
    view.update ("progress 300 200");
    assert_cmpfloat (bar.fraction, CompareOperator.EQ, 1.0);

    view.update ("ask space 2100000000");
    assert_true (says (view, "Free up at least %s to migrate".printf (format_size (2100000000))));
    assert_false (bar.visible);
    button (view, "Try Again").clicked ();
    assert_cmpstr (answers[0], CompareOperator.EQ, "retry");
    assert_true (bar.visible);
    assert_true (says (view, "Migrating your files"));
    view.update ("ask space 5");
    button (view, "Sign In Without Migrating").clicked ();
    assert_cmpstr (answers[1], CompareOperator.EQ, "skip");

    // On battery it tries again by itself once some time has passed
    view.update ("ask battery");
    assert_true (says (view, "Plug in your computer to continue"));
    wait_until (() => answers.length == 3);
    assert_cmpstr (answers[2], CompareOperator.EQ, "retry");

    view.update ("failed The disk reported an error");
    assert_true (view.failed);
    assert_true (says (view, "Your files are safe"));
    assert_true (says (view, "The disk reported an error"));
    button (view, "Try Again").clicked ();
    assert_true (dismissed);
    assert_false (view.failed);
    assert_cmpfloat (bar.fraction, CompareOperator.EQ, 0);
    assert_cmpint (answers.length, CompareOperator.EQ, 3);
}

void test_approver_picker () {
    var named = new Greeter.ApproverPicker ({});
    assert_false (named.parents_only);
    assert_cmpstr (named.user, CompareOperator.EQ, "");
    var chosen = 0;
    named.chosen.connect (() => chosen++);
    var entries = all (named, typeof (Gtk.Entry));
    ((Gtk.Entry) entries[0]).text = "admin";
    ((Gtk.Entry) entries[0]).activate ();
    assert_cmpstr (named.user, CompareOperator.EQ, "admin");
    assert_cmpint (chosen, CompareOperator.EQ, 1);

    var mixed = new Greeter.ApproverPicker ({ { "pat", "Pat", true }, { "sam", "Sam", false } });
    assert_false (mixed.parents_only);
    assert_cmpstr (mixed.user, CompareOperator.EQ, "pat");
    mixed.chosen.connect (() => chosen++);
    var dropdowns = all (mixed, typeof (Gtk.DropDown));
    var dropdown = (Gtk.DropDown) dropdowns[0];
    present (mixed);
    wait_until (() => says (mixed, "Pat"));
    dropdown.selected = 1;
    assert_cmpstr (mixed.user, CompareOperator.EQ, "sam");
    assert_cmpint (chosen, CompareOperator.EQ, 2);

    assert_true (new Greeter.ApproverPicker ({ { "pat", "Pat", true } }).parents_only);
}

void test_encrypt_offer () {
    var status = new Greeter.EncryptOfferView.Status () { tpm = true, mains = false };
    var view = new Greeter.EncryptOfferView (status);
    present (view);
    assert_true (says (view, "Encrypt this computer?"));
    assert_true (says (view, "Plug in your computer to continue"));
    assert_false (button (view, "Continue").sensitive);

    // Without a security chip there is only a passphrase, confirmed by an administrator
    view = new Greeter.EncryptOfferView (new Greeter.EncryptOfferView.Status ());
    present (view);
    assert_cmpint (all (view, typeof (Gtk.CheckButton)).length, CompareOperator.EQ, 1); // only "I have saved it", on the key page
    button (view, "Continue").clicked ();
    var stacks = all (view, typeof (Gtk.Stack));
    var stack = (Gtk.Stack) stacks[0];
    assert_cmpstr (stack.visible_child_name, CompareOperator.EQ, "confirm");
    assert_true (says (view, "An administrator has to agree"));
    button (view, "Back").clicked ();
    assert_cmpstr (stack.visible_child_name, CompareOperator.EQ, "choose");

    var grid = new Gtk.Grid ();
    Greeter.EncryptOfferView.fill (grid, { "a", "b", "c", "d", "e", "f", "g", "h" });
    // Numbered down four columns, so that it can be copied in order
    assert_cmpstr (((Gtk.Label) grid.get_child_at (0, 1)).label, CompareOperator.EQ, "2. b");
    assert_cmpstr (((Gtk.Label) grid.get_child_at (3, 1)).label, CompareOperator.EQ, "8. h");
    Greeter.EncryptOfferView.fill (grid, { "only" });
    assert_cmpstr (((Gtk.Label) grid.get_child_at (0, 0)).label, CompareOperator.EQ, "1. only");
    assert_null (grid.get_child_at (1, 0));
}

void test_recovery_swap () {
    // These reach for the service's socket: never where there is a real one
    if (FileUtils.test ("/run/oculus-encrypt-offer.sock", FileTest.EXISTS)) {
        Test.skip ("this computer runs the encryption service");
        return;
    }
    var view = new Greeter.RecoverySwapView (new Greeter.EncryptOfferView.Status ());
    present (view);
    var done = false;
    view.done.connect (() => done = true);
    assert_true (says (view, "Switch to an easier recovery key?"));
    var entries = all (view, typeof (Gtk.Entry));
    var name = (Gtk.Entry) entries[0];
    var passwords = all (view, typeof (Gtk.PasswordEntry));
    var password = (Gtk.PasswordEntry) passwords[0];
    var show = button (view, "Show New Key");

    // Nothing is sent without a name and a password
    show.clicked ();
    assert_true (show.sensitive);
    name.text = "admin";
    password.text = "secret";
    show.clicked ();
    // With no service the problem is shown and the button comes back
    wait_until (() => show.sensitive && says (view, "No such file"));

    // Skipping goes on even so
    button (view, "Skip").clicked ();
    wait_until (() => done);
}

void test_screen_time () {
    var widget = new Greeter.ScreenTime ("kid");
    var reasons = new GenericArray<string> ();
    var given = 0;
    widget.out_of_time.connect ((reason) => reasons.add (reason));
    widget.time_given.connect (() => given++);
    family.allowed = false;
    present (widget);
    widget.start ();
    wait_until (() => widget.visible);
    assert_cmpstr (reasons[0], CompareOperator.EQ, "bedtime for kid");
    assert_true (says (widget, "Ask for More Time"));

    var menus = all (widget, typeof (Gtk.MenuButton));
    var menu = (Gtk.MenuButton) menus[0];
    var choices = all (menu.popover.child, typeof (Gtk.Button));
    assert_cmpint (choices.length, CompareOperator.EQ, 4);
    ((Gtk.Button) choices[1]).clicked ();
    wait_until (() => says (widget, "Asked a Parent"));
    assert_false (menu.sensitive);
    // The words change as soon as the button is pressed: the call follows
    wait_until (() => {
        family.mutex.lock ();
        var minutes = family.asked_minutes;
        family.mutex.unlock ();
        return minutes == 30;
    });
    family.mutex.lock ();
    family.allowed = true;
    family.mutex.unlock ();

    // A parent answers: the next look finds out
    wait_until (() => given == 1 && !widget.visible);
    assert_cmpint (reasons.length, CompareOperator.EQ, 1);
    widget.stop ();
}

void test_lock_keys () {
    var revealer_box = new Greeter.CapsLockRevealer ();
    present (revealer_box);
    var revealers = all (revealer_box, typeof (Gtk.Revealer));
    var revealer = (Gtk.Revealer) revealers[0];
    assert_false (revealer.reveal_child);
    AtomicInt.set (ref gala.caps, 1);
    gala.caps_lock_state_changed ();
    wait_until (() => revealer.reveal_child && says (revealer_box, "Caps Lock is on"));
    AtomicInt.set (ref gala.num, 1);
    gala.num_lock_state_changed ();
    wait_until (() => says (revealer_box, "Caps Lock & Num Lock are on"));
    AtomicInt.set (ref gala.caps, 0);
    gala.caps_lock_state_changed ();
    wait_until (() => says (revealer_box, "Num Lock is on"));
    AtomicInt.set (ref gala.num, 0);
    gala.num_lock_state_changed ();
    wait_until (() => !revealer.reveal_child);
}

void test_manual_card () {
    var card = new Greeter.ManualCard ();
    present (card);
    var credentials = new GenericArray<string> ();
    var left = false;
    card.provide_credential.connect ((credential) => credentials.add (credential));
    card.go_left.connect (() => left = true);
    var passwords = all (card, typeof (Greeter.PasswordEntry));
    var password = (Greeter.PasswordEntry) passwords[0];
    var entries = all (card, typeof (Gtk.Entry));
    var username = (Gtk.Entry) entries[0];
    assert_false (password.visibility);

    // Two sessions: there is a button to choose between them
    var buttons = all (card, typeof (Greeter.SessionButton));
    assert_true (((Gtk.Widget) buttons[0]).visible);

    password.text = "hunter2";
    password.activate ();
    assert_true (card.connecting);
    assert_false (password.sensitive);
    assert_false (username.sensitive);
    password.activate ();
    assert_cmpint (credentials.length, CompareOperator.EQ, 1);
    assert_cmpstr (credentials[0], CompareOperator.EQ, "hunter2");

    card.wrong_credentials ();
    assert_cmpstr (password.text, CompareOperator.EQ, "");
    assert_true (password.has_css_class (Granite.CssClass.ERROR));
    wait_until (() => !card.connecting);
    assert_true (password.sensitive);
    assert_false (password.has_css_class (Granite.CssClass.ERROR));

    username.text = "nobody";
    card.wrong_username ();
    assert_cmpstr (username.text, CompareOperator.EQ, "");
    assert_true (username.has_css_class (Granite.CssClass.ERROR));
    wait_until (() => !username.has_css_class (Granite.CssClass.ERROR));

    card.focus (Gtk.DirectionType.LEFT);
    assert_true (left);
}

void test_clock () {
    var clock = new Greeter.DateTimeWidget ();
    var labels = all (clock, typeof (Gtk.Label));
    var time = (Gtk.Label) labels[0];
    var date = (Gtk.Label) labels[1];
    assert_cmpstr (date.label, CompareOperator.EQ, new DateTime.now_local ().format (Granite.DateTime.get_default_date_format (true, true, false)));
    clock.is_24h = false;
    var twelve = time.label;
    clock.is_24h = true;
    assert_cmpstr (time.label, CompareOperator.NE, twelve);
}

/* Never released: its watcher ends the daemon with this process */
TestDBus bus_daemon;

int main (string[] args) {
    if (Environment.find_program_in_path ("dbus-daemon") == null) {
        return 77;
    }
    // The "system bus" is this private one too: the real buses are never touched. It starts before GTK, as
    // GTestDBus's watcher must not inherit its drivers, and it clears the display.
    var display = Environment.get_variable ("DISPLAY");
    var wayland = Environment.get_variable ("WAYLAND_DISPLAY");
    bus_daemon = new TestDBus (TestDBusFlags.NONE);
    bus_daemon.up ();
    if (display != null) {
        Environment.set_variable ("DISPLAY", display, true);
    }
    if (wayland != null) {
        Environment.set_variable ("WAYLAND_DISPLAY", wayland, true);
    }
    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", bus_daemon.get_bus_address (), true);
    if (!Gtk.init_check ()) {
        return 77;
    }
    Granite.init ();
    Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);

    gala = new FakeGala ();
    family = new FakeFamily ();
    new Thread<void*> ("services", serve);
    while (AtomicInt.get (ref services_ready) == 0) {
        Thread.usleep (1000);
    }

    // The session button lists the sessions the application offers
    var app = new Gtk.Application ("com.oculusdesktop.greeter.Test", ApplicationFlags.NON_UNIQUE);
    try {
        app.register ();
    } catch (Error e) {
        error ("%s", e.message);
    }
    var select = new SimpleAction.stateful ("select-session", VariantType.STRING, "one");
    var sessions = new VariantDict ();
    sessions.insert_value ("One", "one");
    sessions.insert_value ("Two", "two");
    select.set_state_hint (sessions.end ());
    app.add_action (select);

    var greeter = new TestSuite ("greeter");
    greeter.add (new TestCase ("migration-view", window_up, test_migration_view, window_down));
    greeter.add (new TestCase ("approver-picker", window_up, test_approver_picker, window_down));
    greeter.add (new TestCase ("encrypt-offer", window_up, test_encrypt_offer, window_down));
    greeter.add (new TestCase ("recovery-swap", window_up, test_recovery_swap, window_down));
    greeter.add (new TestCase ("screen-time", window_up, test_screen_time, window_down));
    greeter.add (new TestCase ("lock-keys", window_up, test_lock_keys, window_down));
    greeter.add (new TestCase ("manual-card", window_up, test_manual_card, window_down));
    TestSuite.get_root ().add_suite ((owned) greeter);
    Test.add_func ("/greeter/clock", test_clock);
    return Test.run ();
}
