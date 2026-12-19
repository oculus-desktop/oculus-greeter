/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Shown before the user list on a computer whose system disk is not encrypted (os-image ADR 0028) */
public class Greeter.EncryptOfferView : Gtk.Box {
    /* The offer was answered with Skip: show the user list */
    public signal void skipped ();

    public class Status : Object {
        public bool offer = false;
        public bool swap = false;
        public bool tpm = false;
        public bool mains = true;
        public int progress = -1;
        public string? failed = null;
    }

    private const string SOCKET = "/run/oculus-encrypt-offer.sock";

    private Gtk.Stack stack;
    private Gtk.CheckButton automatic_button;
    private Gtk.Button continue_button;
    private Gtk.Label power_label;
    private Gtk.Grid key_grid;
    private Gtk.CheckButton saved_button;
    private Gtk.Button saved_next_button;
    private Gtk.Entry user_entry;
    private Gtk.PasswordEntry password_entry;
    private Gtk.Button restart_button;
    private Gtk.Label error_label;
    private bool tpm = false;

    internal static async Json.Object call (Json.Builder request) throws GLib.Error {
        var connection = yield new SocketClient ().connect_async (new UnixSocketAddress (SOCKET), null);
        var generator = new Json.Generator () { root = request.end_object ().get_root () };
        yield connection.output_stream.write_all_async ((generator.to_data (null) + "\n").data, Priority.DEFAULT, null, null);
        var reply = yield new DataInputStream (connection.input_stream).read_line_async (Priority.DEFAULT, null);
        var parser = new Json.Parser ();
        parser.load_from_data (reply ?? "{}");
        return parser.get_root ().get_object ();
    }

    internal static Json.Builder operation (string name) {
        var builder = new Json.Builder ();
        builder.begin_object ();
        builder.set_member_name ("op").add_string_value (name);
        return builder;
    }

    /* Null when the service is not there, as on an older system image */
    public static async Status? query () {
        try {
            var reply = yield call (operation ("status"));
            var status = new Status ();
            status.offer = reply.get_boolean_member_with_default ("offer", false);
            status.swap = reply.get_boolean_member_with_default ("swap", false);
            status.tpm = reply.get_boolean_member_with_default ("tpm", false);
            status.mains = reply.get_boolean_member_with_default ("mains", true);
            if (reply.has_member ("progress") && !reply.get_null_member ("progress")) {
                status.progress = (int) reply.get_int_member ("progress");
            }

            if (reply.has_member ("failed") && !reply.get_null_member ("failed")) {
                status.failed = reply.get_string_member ("failed");
            }

            return status;
        } catch (Error e) {
            debug ("No encryption offer: %s", e.message);
            return null;
        }
    }

    public EncryptOfferView (Status status) {
        tpm = status.tpm;
        build (status);
    }

    internal static Gtk.Label text (string label, bool heading = false) {
        var widget = new Gtk.Label (label) {
            wrap = true,
            justify = CENTER,
            max_width_chars = 46
        };
        if (heading) {
            widget.add_css_class (Granite.STYLE_CLASS_H2_LABEL);
        }

        return widget;
    }

    internal static Gtk.Box row (Gtk.Widget first, Gtk.Widget second) {
        var box = new Gtk.Box (HORIZONTAL, 12) {
            homogeneous = true,
            halign = CENTER,
            margin_top = 12
        };
        box.append (first);
        box.append (second);
        return box;
    }

    private static Gtk.Box choice (Gtk.CheckButton button, string description) {
        var label = new Gtk.Label (description) {
            wrap = true,
            xalign = 0,
            max_width_chars = 42,
            margin_start = 28
        };
        label.add_css_class (Granite.CssClass.DIM);
        var box = new Gtk.Box (VERTICAL, 3);
        box.append (button);
        box.append (label);
        return box;
    }

    private void build (Status status) {
        orientation = VERTICAL;
        halign = CENTER;
        valign = CENTER;
        vexpand = true;

        var choose = new Gtk.Box (VERTICAL, 12);
        choose.append (text (_("Encrypt this computer?"), true));
        choose.append (text (_("Encryption protects your files if the computer is lost or stolen. It is also needed to move home folders to the new format.")));

        automatic_button = new Gtk.CheckButton.with_label (_("Unlock automatically (no passphrase)"));
        var passphrase_button = new Gtk.CheckButton.with_label (_("Ask for a passphrase at startup")) {
            group = automatic_button
        };
        var passphrase_description = _("You will restart and choose a passphrase, which is then needed every time the computer starts. If you forget it, your files cannot be recovered. Also protects your files if the computer is stolen.");
        if (tpm) {
            automatic_button.active = true;
            choose.append (choice (automatic_button, _("This computer’s security chip unlocks the disk at startup. Protects a drive that is removed or thrown away, not a computer that is stolen whole.")));
            choose.append (choice (passphrase_button, passphrase_description));
        } else {
            choose.append (text (passphrase_description));
        }

        power_label = text (_("Plug in your computer to continue"));
        power_label.add_css_class (Granite.CssClass.ERROR);
        power_label.visible = !status.mains;
        choose.append (power_label);

        var skip_button = new Gtk.Button.with_label (_("Skip"));
        continue_button = new Gtk.Button.with_label (_("Continue")) {
            sensitive = status.mains
        };
        continue_button.add_css_class (Granite.CssClass.SUGGESTED);
        choose.append (row (skip_button, continue_button));
        var later_label = text (_("You can do this later in System Settings → Disks."));
        later_label.add_css_class (Granite.CssClass.DIM);
        choose.append (later_label);

        var key = new Gtk.Box (VERTICAL, 12);
        key.append (text (_("Your recovery key"), true));
        key.append (text (_("Write this down, in order. You need it if the security chip stops unlocking the disk, for example after a firmware change.")));
        key_grid = new Gtk.Grid () {
            column_spacing = 18,
            row_spacing = 4,
            halign = CENTER
        };
        key.append (key_grid);
        saved_button = new Gtk.CheckButton.with_label (_("I have saved it")) {
            halign = CENTER
        };
        key.append (saved_button);
        var key_back_button = new Gtk.Button.with_label (_("Back"));
        saved_next_button = new Gtk.Button.with_label (_("Continue")) {
            sensitive = false
        };
        saved_next_button.add_css_class (Granite.CssClass.SUGGESTED);
        saved_button.toggled.connect (() => saved_next_button.sensitive = saved_button.active);
        key.append (row (key_back_button, saved_next_button));

        var confirm = new Gtk.Box (VERTICAL, 12);
        confirm.append (text (_("Administrator password"), true));
        confirm.append (text (_("An administrator has to agree. The computer then restarts.")));
        user_entry = new Gtk.Entry () {
            placeholder_text = _("Username")
        };
        password_entry = new Gtk.PasswordEntry () {
            placeholder_text = _("Password"),
            show_peek_icon = true
        };
        confirm.append (user_entry);
        confirm.append (password_entry);
        error_label = text ("");
        error_label.add_css_class (Granite.CssClass.ERROR);
        error_label.visible = false;
        confirm.append (error_label);
        var confirm_back_button = new Gtk.Button.with_label (_("Back"));
        restart_button = new Gtk.Button.with_label (_("Restart"));
        restart_button.add_css_class (Granite.CssClass.SUGGESTED);
        confirm.append (row (confirm_back_button, restart_button));

        stack = new Gtk.Stack () {
            transition_type = CROSSFADE,
            vhomogeneous = false,
            interpolate_size = true
        };
        stack.add_named (choose, "choose");
        stack.add_named (key, "key");
        stack.add_named (confirm, "confirm");

        var card = new Gtk.Box (VERTICAL, 0) {
            width_request = 420
        };
        stack.margin_top = stack.margin_bottom = stack.margin_start = stack.margin_end = 24;
        card.append (stack);
        card.add_css_class (Granite.CssClass.CARD);
        append (card);

        skip_button.clicked.connect (() => skip.begin ());
        continue_button.clicked.connect (() => {
            if (tpm && automatic_button.active) {
                show_key.begin ();
            } else {
                stack.visible_child_name = "confirm";
                user_entry.grab_focus ();
            }
        });
        key_back_button.clicked.connect (() => {
            stack.visible_child_name = "choose";
            continue_button.grab_focus ();
        });
        saved_next_button.clicked.connect (() => {
            stack.visible_child_name = "confirm";
            user_entry.grab_focus ();
        });
        confirm_back_button.clicked.connect (() => stack.visible_child_name = "choose");
        user_entry.activate.connect (() => password_entry.grab_focus ());
        password_entry.activate.connect (() => encrypt.begin ());
        restart_button.clicked.connect (() => encrypt.begin ());
    }

    public override bool grab_focus () {
        return continue_button.grab_focus ();
    }

    private async void skip () {
        try {
            yield call (operation ("skip"));
        } catch (Error e) {
            warning (e.message);
        }

        skipped ();
    }

    /* Numbered, down four columns, so that it can be copied without losing the place */
    internal static void fill (Gtk.Grid grid, string[] words) {
        while (grid.get_first_child () != null) {
            grid.remove (grid.get_first_child ());
        }

        var rows = (words.length + 3) / 4;
        for (var i = 0; i < words.length; i++) {
            grid.attach (new Gtk.Label ("%d. %s".printf (i + 1, words[i])) { xalign = 0 }, i / rows, i % rows);
        }
    }

    private async void show_key () {
        try {
            var reply = yield call (operation ("key"));
            var words = reply.get_string_member ("key").split (" ");
            fill (key_grid, words);

            saved_button.active = false;
            stack.visible_child_name = "key";
            saved_button.grab_focus ();
        } catch (Error e) {
            warning (e.message);
        }
    }

    private async void encrypt () {
        if (user_entry.text == "" || password_entry.text == "" || !restart_button.sensitive) {
            return;
        }

        restart_button.sensitive = false;
        error_label.visible = false;
        var request = operation ("encrypt");
        request.set_member_name ("mode").add_string_value (tpm && automatic_button.active ? "tpm" : "passphrase");
        request.set_member_name ("user").add_string_value (user_entry.text);
        request.set_member_name ("password").add_string_value (password_entry.text);

        string? problem = null;
        try {
            var reply = yield call (request);
            if (reply.has_member ("error")) {
                problem = reply.get_string_member ("error");
                if (problem == "password") {
                    problem = _("That is not an administrator’s name and password");
                }
            }
        } catch (Error e) {
            problem = e.message;
        }

        // On success the button stays off: the computer is restarting
        if (problem != null) {
            error_label.label = problem;
            error_label.visible = true;
            restart_button.sensitive = true;
        }
    }
}
