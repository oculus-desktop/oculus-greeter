/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Shown before the user list on a computer whose system disk is not encrypted (os-image ADR 0028) */
public class Greeter.EncryptOfferView : Gtk.Box {
    /* The offer was answered with Skip: show the user list */
    public signal void skipped ();

    public struct Approver {
        public string user;
        public string name;
        public bool parent;
    }

    public class Status : Object {
        public Approver[] approvers = {};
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
    private ApproverPicker picker;
    private Gtk.Button saved_back_button;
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

            if (reply.has_member ("approvers")) {
                Approver[] approvers = {};
                reply.get_array_member ("approvers").foreach_element ((array, i, node) => {
                    var member = node.get_object ();
                    approvers += Approver () {
                        user = member.get_string_member ("user"),
                        name = member.get_string_member ("name"),
                        parent = member.get_boolean_member ("parent")
                    };
                });
                status.approvers = approvers;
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
        picker = new ApproverPicker (status.approvers);
        var parents = picker.parents_only;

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

        var skip_button = new Gtk.Button.with_label (parents ? _("Not Now") : _("Skip"));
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
        saved_back_button = new Gtk.Button.with_label (_("Back"));
        /* On a child's computer the parent has already agreed, so this is the last step */
        saved_next_button = new Gtk.Button.with_label (parents ? _("Restart") : _("Continue")) {
            sensitive = false
        };
        saved_next_button.add_css_class (Granite.CssClass.SUGGESTED);
        saved_button.toggled.connect (() => saved_next_button.sensitive = saved_button.active);
        key.append (row (saved_back_button, saved_next_button));

        var confirm = new Gtk.Box (VERTICAL, 12);
        confirm.append (text (parents ? _("A parent has to agree") : _("Administrator password"), true));
        confirm.append (text (parents
            ? _("Ask a parent to enter their password. The computer restarts to encrypt.")
            : _("An administrator has to agree. The computer then restarts.")));
        password_entry = new Gtk.PasswordEntry () {
            placeholder_text = _("Password"),
            show_peek_icon = true
        };
        confirm.append (picker);
        confirm.append (password_entry);
        error_label = text ("");
        error_label.add_css_class (Granite.CssClass.ERROR);
        error_label.visible = false;
        confirm.append (error_label);
        var confirm_back_button = new Gtk.Button.with_label (_("Back"));
        restart_button = new Gtk.Button.with_label (_("Restart"));
        restart_button.add_css_class (Granite.CssClass.SUGGESTED);
        confirm.append (row (confirm_back_button, restart_button));
        if (parents) {
            var never_button = new Gtk.Button.with_label (_("Don’t Ask Again")) { halign = CENTER };
            never_button.add_css_class ("flat");
            never_button.clicked.connect (() => never.begin ());
            confirm.append (never_button);
        }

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
            var automatic = tpm && automatic_button.active;
            if (automatic && !parents) {
                show_key.begin ();
            } else {
                restart_button.label = automatic ? _("Continue") : _("Restart");
                show_confirm ();
            }
        });
        saved_back_button.clicked.connect (() => {
            stack.visible_child_name = "choose";
            continue_button.grab_focus ();
        });
        saved_next_button.clicked.connect (() => {
            if (parents) {
                encrypt.begin ();
            } else {
                show_confirm ();
            }
        });
        confirm_back_button.clicked.connect (() => stack.visible_child_name = "choose");
        picker.chosen.connect (() => password_entry.grab_focus ());
        password_entry.activate.connect (() => approve ());
        restart_button.clicked.connect (() => approve ());
    }

    public override bool grab_focus () {
        return continue_button.grab_focus ();
    }

    private void show_confirm () {
        password_entry.text = "";
        error_label.visible = false;
        stack.visible_child_name = "confirm";
        password_entry.grab_focus ();
    }

    /* A parent's password comes before the recovery key, so that a child does not see it alone */
    private void approve () {
        if (picker.parents_only && tpm && automatic_button.active) {
            show_key.begin ();
        } else {
            encrypt.begin ();
        }
    }

    private void add_approval (Json.Builder request) {
        request.set_member_name ("user").add_string_value (picker.user);
        request.set_member_name ("password").add_string_value (password_entry.text);
    }

    private static string explain (string problem) {
        return problem == "password" ? _("That password is not right") : problem;
    }

    private void show_problem (string problem) {
        stack.visible_child_name = "confirm";
        error_label.label = explain (problem);
        error_label.visible = true;
    }

    private async void never () {
        if (password_entry.text == "") {
            password_entry.grab_focus ();
            return;
        }

        var request = operation ("skip");
        add_approval (request);
        try {
            var reply = yield call (request);
            if (reply.has_member ("error")) {
                show_problem (reply.get_string_member ("error"));
                return;
            }
        } catch (Error e) {
            show_problem (e.message);
            return;
        }

        skipped ();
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
        var request = operation ("key");
        if (picker.parents_only) {
            if (password_entry.text == "") {
                return;
            }

            add_approval (request);
        }

        try {
            var reply = yield call (request);
            if (reply.has_member ("error")) {
                show_problem (reply.get_string_member ("error"));
                return;
            }

            error_label.visible = false;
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
        if (picker.user == "" || password_entry.text == "" || !restart_button.sensitive) {
            return;
        }

        restart_button.sensitive = false;
        saved_next_button.sensitive = false;
        error_label.visible = false;
        var request = operation ("encrypt");
        request.set_member_name ("mode").add_string_value (tpm && automatic_button.active ? "tpm" : "passphrase");
        add_approval (request);

        string? problem = null;
        try {
            var reply = yield call (request);
            if (reply.has_member ("error")) {
                problem = reply.get_string_member ("error");
            }
        } catch (Error e) {
            problem = e.message;
        }

        // On success the buttons stay off: the computer is restarting
        if (problem != null) {
            show_problem (problem);
            restart_button.sensitive = true;
            saved_next_button.sensitive = saved_button.active;
        }
    }
}
