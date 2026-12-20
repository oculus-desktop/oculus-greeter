/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Offers to exchange the system disk's recovery key of random letters for one of English words */
public class Greeter.RecoverySwapView : Gtk.Box {
    /* Skipped or finished: show the user list */
    public signal void done ();

    private Gtk.Stack stack;
    private ApproverPicker picker;
    private Gtk.PasswordEntry password_entry;
    private Gtk.Entry old_entry;
    private Gtk.Label error_label;
    private Gtk.Button show_button;
    private Gtk.Grid key_grid;
    private Gtk.Button written_button;
    private Gtk.Label confirm_error_label;
    private Gtk.Entry[] word_entries = {};
    private Gtk.Label[] word_labels = {};

    public RecoverySwapView (EncryptOfferView.Status status) {
        build (status);
    }

    private void build (EncryptOfferView.Status status) {
        picker = new ApproverPicker (status.approvers);
        var parents = picker.parents_only;

        orientation = VERTICAL;
        halign = CENTER;
        valign = CENTER;
        vexpand = true;

        var ask = new Gtk.Box (VERTICAL, 12);
        ask.append (EncryptOfferView.text (parents ? _("A parent has to agree") : _("Switch to an easier recovery key?"), true));
        ask.append (EncryptOfferView.text (parents
            ? _("This computer’s recovery key can be English words instead of random letters. The old key stops working. Ask a parent to enter their password.")
            : _("Your recovery key can be English words instead of random letters. Your old key stops working. An administrator has to agree.")));
        password_entry = new Gtk.PasswordEntry () { placeholder_text = _("Password"), show_peek_icon = true };
        old_entry = new Gtk.Entry () { placeholder_text = _("Current recovery key"), visible = false };
        error_label = EncryptOfferView.text ("");
        error_label.add_css_class (Granite.CssClass.ERROR);
        error_label.visible = false;
        ask.append (picker);
        ask.append (password_entry);
        ask.append (old_entry);
        ask.append (error_label);
        var skip_button = new Gtk.Button.with_label (parents ? _("Not Now") : _("Skip"));
        show_button = new Gtk.Button.with_label (_("Show New Key"));
        show_button.add_css_class (Granite.CssClass.SUGGESTED);
        ask.append (EncryptOfferView.row (skip_button, show_button));
        if (parents) {
            var never_button = new Gtk.Button.with_label (_("Don’t Ask Again")) { halign = CENTER };
            never_button.add_css_class ("flat");
            never_button.clicked.connect (() => skip.begin (true));
            ask.append (never_button);
        }
        var later_label = EncryptOfferView.text (_("You can do this later in System Settings → Disks."));
        later_label.add_css_class (Granite.CssClass.DIM);
        ask.append (later_label);

        var key = new Gtk.Box (VERTICAL, 12);
        key.append (EncryptOfferView.text (_("Your new recovery key"), true));
        key.append (EncryptOfferView.text (_("Write this down, in order. You will be asked for some of the words next.")));
        key_grid = new Gtk.Grid () { column_spacing = 18, row_spacing = 4, halign = CENTER };
        key.append (key_grid);
        written_button = new Gtk.Button.with_label (_("I have saved it")) { halign = CENTER, margin_top = 12 };
        written_button.add_css_class (Granite.CssClass.SUGGESTED);
        key.append (written_button);

        var confirm = new Gtk.Box (VERTICAL, 12);
        confirm.append (EncryptOfferView.text (_("Check your copy"), true));
        for (var i = 0; i < 3; i++) {
            var label = new Gtk.Label ("") { xalign = 0 };
            var entry = new Gtk.Entry ();
            label.mnemonic_widget = entry;
            entry.activate.connect (() => confirm_words.begin ());
            word_labels += label;
            word_entries += entry;
            confirm.append (label);
            confirm.append (entry);
        }

        confirm_error_label = EncryptOfferView.text ("");
        confirm_error_label.add_css_class (Granite.CssClass.ERROR);
        confirm_error_label.visible = false;
        confirm.append (confirm_error_label);
        var back_button = new Gtk.Button.with_label (_("Back"));
        var confirm_button = new Gtk.Button.with_label (_("Confirm"));
        confirm_button.add_css_class (Granite.CssClass.SUGGESTED);
        confirm.append (EncryptOfferView.row (back_button, confirm_button));

        stack = new Gtk.Stack () {
            transition_type = CROSSFADE,
            vhomogeneous = false,
            interpolate_size = true,
            margin_top = 24,
            margin_bottom = 24,
            margin_start = 24,
            margin_end = 24
        };
        stack.add_named (ask, "ask");
        stack.add_named (key, "key");
        stack.add_named (confirm, "confirm");

        var card = new Gtk.Box (VERTICAL, 0) { width_request = 420 };
        card.add_css_class (Granite.CssClass.CARD);
        card.append (stack);
        append (card);

        skip_button.clicked.connect (() => skip.begin (false));
        show_button.clicked.connect (() => start.begin ());
        picker.chosen.connect (() => password_entry.grab_focus ());
        password_entry.activate.connect (() => start.begin ());
        old_entry.activate.connect (() => start.begin ());
        written_button.clicked.connect (() => {
            stack.visible_child_name = "confirm";
            word_entries[0].grab_focus ();
        });
        back_button.clicked.connect (() => {
            stack.visible_child_name = "key";
            written_button.grab_focus ();
        });
        confirm_button.clicked.connect (() => confirm_words.begin ());
    }

    public override bool grab_focus () {
        return password_entry.grab_focus ();
    }

    /* for_good: with a parent's password, on a child's computer */
    private async void skip (bool for_good) {
        if (for_good && password_entry.text == "") {
            password_entry.grab_focus ();
            return;
        }

        var request = EncryptOfferView.operation ("swap-skip");
        if (for_good) {
            request.set_member_name ("user").add_string_value (picker.user);
            request.set_member_name ("password").add_string_value (password_entry.text);
        }

        try {
            var reply = yield EncryptOfferView.call (request);
            if (reply.has_member ("error")) {
                error_label.label = _("That password is not right");
                error_label.visible = true;
                return;
            }
        } catch (Error e) {
            warning (e.message);
        }

        done ();
    }

    private async void start () {
        if (picker.user == "" || password_entry.text == "" || !show_button.sensitive) {
            return;
        }

        show_button.sensitive = false;
        error_label.visible = false;
        var request = EncryptOfferView.operation ("swap-start");
        request.set_member_name ("user").add_string_value (picker.user);
        request.set_member_name ("password").add_string_value (password_entry.text);
        request.set_member_name ("old").add_string_value (old_entry.text);

        string? problem = null;
        try {
            var reply = yield EncryptOfferView.call (request);
            if (reply.has_member ("error")) {
                problem = reply.get_string_member ("error");
                if (problem == "password") {
                    problem = _("That password is not right");
                } else if (problem == "old-key") {
                    old_entry.visible = true;
                    problem = _("Type the current recovery key");
                }
            } else {
                string[] words = {};
                reply.get_array_member ("words").foreach_element ((array, i, node) => words += node.get_string ());
                EncryptOfferView.fill (key_grid, words);
                var positions = reply.get_array_member ("confirm");
                for (var i = 0; i < 3; i++) {
                    word_labels[i].label = _("Word %d").printf ((int) positions.get_int_element (i));
                    word_entries[i].text = "";
                }

                stack.visible_child_name = "key";
                written_button.grab_focus ();
            }
        } catch (Error e) {
            problem = e.message;
        }

        show_button.sensitive = true;
        if (problem != null) {
            error_label.label = problem;
            error_label.visible = true;
        }
    }

    private async void confirm_words () {
        var request = EncryptOfferView.operation ("swap-confirm");
        request.set_member_name ("words").add_string_value (
            "%s %s %s".printf (word_entries[0].text.strip (), word_entries[1].text.strip (), word_entries[2].text.strip ())
        );

        try {
            var reply = yield EncryptOfferView.call (request);
            if (!reply.has_member ("error")) {
                done ();
                return;
            }

            confirm_error_label.label = reply.get_string_member ("error");
        } catch (Error e) {
            confirm_error_label.label = e.message;
        }

        confirm_error_label.visible = true;
    }
}
