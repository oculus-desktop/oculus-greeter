/*
 * SPDX-License-Identifier: GPL-2.0-or-later
 * SPDX-FileCopyrightText: 2018-2026 elementary, Inc. (https://elementary.io)
 *
 * Authors: Corentin Noël <corentin@elementary.io>
 */

public class Greeter.MainWindow : Gtk.ApplicationWindow {
    public Greeter.GreetdClient greetd_client { private get; construct; }

    private Pantheon.Desktop.Greeter? desktop_greeter;
    private GLib.Queue<unowned Greeter.UserCard> user_cards;
    private Gtk.SizeGroup card_size_group;
    private Adw.Carousel carousel;
    private Greeter.Settings settings;
    private GLib.Settings gsettings;
    private Gtk.Revealer datetime_revealer;
    private Greeter.DateTimeWidget datetime_widget;

    private int current_user_card_index = -1;
    private unowned Greeter.BaseCard? current_card = null;

    private bool installer_mode = false;

    public MainWindow (Greeter.GreetdClient greetd_client) {
        Object (greetd_client: greetd_client);
    }

    construct {
        decorated = false;

        gsettings = new GLib.Settings ("io.elementary.greeter");
        settings = new Greeter.Settings ();

        greetd_client.show_message.connect (show_message);
        greetd_client.show_prompt.connect (show_prompt);
        greetd_client.authentication_complete.connect (authentication_complete);
        greetd_client.migration.connect ((status) => {
            carousel.interactive = status == "done";
            var user_card = current_card as Greeter.UserCard;
            if (status == "done") {
                user_card?.end_migration ();
            } else if (user_card != null) {
                user_card.show_migration (status);
            } else if (status.has_prefix ("ask ")) {
                // Manual login has nowhere to ask: sign in as before, and ask from the user list another time
                greetd_client.answer_migration.begin ("skip");
            }
        });

        var manual_login_button = new Gtk.ToggleButton.with_label (_("Manual Login…"));

        var extra_login_box = new Gtk.Box (HORIZONTAL, 12) {
            homogeneous = true,
            halign = CENTER,
            valign = END,
            vexpand = true
        };
        if (greetd_client.show_manual_login_hint && !Greeter.Application.lock_mode) {
            extra_login_box.append (manual_login_button);
        }

        datetime_widget = new Greeter.DateTimeWidget ();

        datetime_revealer = new Gtk.Revealer () {
            child = datetime_widget,
            transition_type = CROSSFADE,
            valign = CENTER,
            vexpand = true
        };

        user_cards = new GLib.Queue<unowned Greeter.UserCard> ();

        var manual_card = new Greeter.ManualCard ();

        carousel = new Adw.Carousel () {
            allow_long_swipes = true,
            vexpand = true
        };

        var manual_login_stack = new Gtk.Stack () {
            transition_type = Gtk.StackTransitionType.CROSSFADE
        };
        manual_login_stack.add_child (carousel);
        manual_login_stack.add_child (manual_card);

        var main_box = new Gtk.Box (VERTICAL, 24) {
            margin_top = 24,
            margin_bottom = 24
        };
        main_box.append (datetime_revealer);
        main_box.append (manual_login_stack);
        main_box.append (extra_login_box);

        child = main_box;

        if (!Greeter.Application.lock_mode) {
            offer_encryption.begin (manual_login_stack, extra_login_box);
        }

        manual_login_button.toggled.connect (() => {
            cancel_authentication ();

            if (manual_login_button.active) {
                manual_login_stack.visible_child = manual_card;
                current_card = manual_card;
            } else {
                manual_login_stack.visible_child = carousel;
                current_card = user_cards.peek_nth (current_user_card_index);

                try {
                    greetd_client.authenticate (((UserCard) current_card).user.user_name);
                } catch (Error e) {
                    critical (e.message);
                }
            }
        });

        card_size_group = new Gtk.SizeGroup (Gtk.SizeGroupMode.HORIZONTAL);
        card_size_group.add_widget (extra_login_box);
        card_size_group.add_widget (manual_card);

        manual_login_button.sensitive = !greetd_client.hide_users_hint;
        manual_login_button.active = greetd_client.hide_users_hint;

        unowned var user_manager = Act.UserManager.get_default ();
        user_manager.user_added.connect (() => load_users.begin ());

        if (user_manager.is_loaded) {
            load_users.begin (show_greeter_window);
        } else {
            user_manager.notify["is-loaded"].connect (() => load_users.begin (show_greeter_window));
        }

        manual_card.start_authentication.connect (do_connect_username);
        manual_card.provide_credential.connect (do_connect);

        var key_controller = new Gtk.EventControllerKey () {
            propagation_phase = CAPTURE
        };
        key_controller.key_pressed.connect ((keyval, keycode, state) => {
            if (!(current_card is UserCard)) {
                return Gdk.EVENT_PROPAGATE;
            }

            unowned var focused_entry = get_focus () as Gtk.Entry;
            if (focused_entry == null || !focused_entry.is_ancestor (current_card) || focused_entry.text != "") {
                return Gdk.EVENT_PROPAGATE;
            }

            var ltr = Gtk.StateFlags.DIR_LTR in get_state_flags ();

            if (keyval == Gdk.Key.Left) {
                if (ltr) {
                    go_previous ();
                } else {
                    go_next ();
                }
                return Gdk.EVENT_STOP;
            } else if (keyval == Gdk.Key.Right) {
                if (ltr) {
                    go_next ();
                } else {
                    go_previous ();
                }
                return Gdk.EVENT_STOP;
            }

            return Gdk.EVENT_PROPAGATE;
        });
        ((Gtk.Widget) this).add_controller (key_controller);

        carousel.page_changed.connect (handle_page_changed);

        maximize ();

        if (settings.activate_numlock) {
            try {
                Process.spawn_async (null, { "numlockx", "on" }, null, SpawnFlags.SEARCH_PATH, null, null);
            } catch (Error e) {
                warning ("Unable to spawn numlockx to set numlock state");
            }
        }

        main_box.realize.connect (init_panel);
    }

    /* A question asked before the user list, which has the keyboard until it is answered */
    private Gtk.Widget? before_sign_in = null;

    private Gtk.Widget show_first (Gtk.Widget view, Gtk.Stack login_stack, Gtk.Box extra_box) {
        var previous = login_stack.visible_child;
        login_stack.add_child (view);
        login_stack.visible_child = view;
        before_sign_in = view;
        view.grab_focus ();
        datetime_revealer.visible = false;
        extra_box.visible = false;
        return previous;
    }

    private void show_sign_in (Gtk.Widget view, Gtk.Widget previous, Gtk.Stack login_stack, Gtk.Box extra_box) {
        before_sign_in = null;
        login_stack.visible_child = previous;
        datetime_revealer.visible = true;
        extra_box.visible = true;
        current_card?.grab_focus ();
        login_stack.remove (view);
    }

    /* Before anyone signs in, on a computer that could be encrypted and has not said no */
    private async void offer_encryption (Gtk.Stack login_stack, Gtk.Box extra_box) {
        var status = yield Greeter.EncryptOfferView.query ();
        if (status == null) {
            return;
        }

        if (status.offer) {
            var view = new Greeter.EncryptOfferView (status);
            var previous = show_first (view, login_stack, extra_box);
            view.skipped.connect (() => show_sign_in (view, previous, login_stack, extra_box));
            return;
        }

        if (status.swap) {
            var view = new Greeter.RecoverySwapView (status);
            var previous = show_first (view, login_stack, extra_box);
            view.done.connect (() => show_sign_in (view, previous, login_stack, extra_box));
            return;
        }

        if (status.failed != null) {
            var failure = new Gtk.Label (_("The disk was not encrypted: %s").printf (status.failed)) { wrap = true };
            failure.add_css_class ("status");
            datetime_widget.append (failure);
        }

        if (status.progress < 0) {
            return;
        }

        // Under the date: the bottom of a small screen is already full
        var progress = new Gtk.Label ("");
        progress.add_css_class ("status");
        datetime_widget.append (progress);
        var current = status;
        while (current != null && current.progress >= 0) {
            progress.label = _("Encrypting disk: %d%%").printf (current.progress);
            Timeout.add_seconds_once (10, () => offer_encryption.callback ());
            yield;
            current = yield Greeter.EncryptOfferView.query ();
        }

        datetime_widget.remove (progress);
    }

    /* A significant delay is required in order for the window and card to be focused at boot.
     * TODO: Find whether boot sequence can be tweaked to fix this.
     */
    private void show_greeter_window () {
       // Seen at once, so the boot splash fades straight into the card (oculus-afterimage)
       Idle.add (() => {
           add_css_class ("initialized");
           return Source.REMOVE;
       });

       Timeout.add (500, () => {
           if (before_sign_in != null) {
               before_sign_in.grab_focus ();
           } else {
               current_card?.grab_focus ();
           }

           return Source.REMOVE;
       });
    }

    private void init_panel () {
        // We have to wrap in Idle otherwise the Meta.Window of the WaylandSurface in Gala is still null
        Idle.add_once (init_wl);
    }

    private static Wl.RegistryListener registry_listener;
    private void init_wl () {
        registry_listener.global = registry_handle_global;
        unowned var display = Gdk.Display.get_default ();
        if (display is Gdk.Wayland.Display) {
            unowned var wl_display = ((Gdk.Wayland.Display) display).get_wl_display ();
            var wl_registry = wl_display.get_registry ();
            wl_registry.add_listener (
                registry_listener,
                this
            );

            if (wl_display.roundtrip () < 0) {
                return;
            }
        }
    }

    public void registry_handle_global (Wl.Registry wl_registry, uint32 name, string @interface, uint32 version) {
        if (@interface == "io_elementary_pantheon_shell_v1") {
            var desktop_shell = wl_registry.bind<Pantheon.Desktop.Shell> (name, ref Pantheon.Desktop.Shell.iface, uint32.min (version, 1));
            unowned var surface = get_surface ();
            if (surface is Gdk.Wayland.Surface) {
                unowned var wl_surface = ((Gdk.Wayland.Surface) surface).get_wl_surface ();
                desktop_greeter = desktop_shell.get_greeter (wl_surface);
                desktop_greeter.make_greeter ();
            }
        }
    }

    private string? last_error_message = null;

    private void show_message (string text, Greeter.MessageType type) {
        if (type == Greeter.MessageType.ERROR) {
            last_error_message = text;
        }

        var messagetext = Greeter.FPrintUtils.string_to_messagetext (text);
        switch (messagetext) {
            case Greeter.FPrintUtils.MessageText.FPRINT_TIMEOUT:
            case Greeter.FPrintUtils.MessageText.FPRINT_ERROR:
            case Greeter.FPrintUtils.MessageText.OTHER:
                current_card.use_fingerprint = false;
                break;
            default:
                current_card.use_fingerprint = true;
                break;
        }
    }

    // A wrong password needs no words: the card shakes, as on elementary OS. Other reasons are worth reading.
    private string? take_error_message () {
        var message = last_error_message;
        last_error_message = null;

        // What systemd-homed says for a plain wrong password
        if (message != null && message.has_prefix ("Password incorrect")) {
            return null;
        }

        return message;
    }

    private void show_prompt (string text, Greeter.PromptType type = Greeter.PromptType.QUESTION) {
        if (greetd_client.was_answered) {
            // systemd-homed asks again instead of failing. The next answer goes to this prompt.
            var user_card = current_card as Greeter.UserCard;
            var message = take_error_message ();
            if (user_card != null && message != null) {
                user_card.show_error (message);
            }

            current_card.wrong_credentials ();
            carousel.interactive = true;
        } else if (current_card is ManualCard) {
            if (type == Greeter.PromptType.SECRET) {
                ((ManualCard) current_card).ask_password ();
            } else {
                ((ManualCard) current_card).wrong_username ();
            }
        }
    }

    // Called after the credentials are checked, might be authenticated or not.
    private void show_start_session_error (Error e) {
        var error_dialog = new Granite.MessageDialog.with_image_from_icon_name (
            _("Unable to Log In"),
            _("Starting the session has failed."),
            "dialog-error",
            Gtk.ButtonsType.CLOSE
        );
        error_dialog.show_error_details (e.message);
        error_dialog.present ();
        error_dialog.response.connect (error_dialog.destroy);
    }

    /**
     * Hands the screen over to the session without the console showing in between (oculus-afterimage): the greeter's
     * own widgets fade, then the compositor unblurs the wallpaper and has its last frame held. Whatever goes wrong
     * here, the session still starts, as it did before.
     */
    private async void start_session_after_afterimage (string session) {
        remove_css_class ("initialized");
        add_css_class ("leaving");

        Greeter.AfterimageProxy? gala = null;
        try {
            gala = yield Bus.get_proxy<Greeter.AfterimageProxy> (
                SESSION, "com.oculusdesktop.gala.Afterimage", "/com/oculusdesktop/gala/Afterimage",
                DBusProxyFlags.DO_NOT_LOAD_PROPERTIES | DBusProxyFlags.DO_NOT_CONNECT_SIGNALS
            );
            ((DBusProxy) gala).set_default_timeout (5000);
            yield gala.prepare ();
        } catch (Error e) {
            warning ("The screen is not held for the session: %s", e.message);
        }

        try {
            greetd_client.start_session_sync (session);
        } catch (Error e) {
            remove_css_class ("leaving");
            add_css_class ("initialized");
            show_start_session_error (e);
            return;
        }

        // greetd now waits for the compositor to exit, and kills it after 5 seconds if it does not: ask it to
        if (gala != null) {
            try {
                yield gala.finish_greeter ();
            } catch (Error e) {
                warning ("Cannot ask the compositor to exit: %s", e.message);
            }
        }
    }

    private void authentication_complete () {
        var user_card = current_card as Greeter.UserCard;
        if (user_card != null) {
            gsettings.set_string ("last-user", user_card.user.user_name);
        }

        if (greetd_client.is_authenticated) {
            try {
                unowned var session = application.get_action_state ("select-session").get_string ();

                // If the greeter is running on the install medium, check if the Installer has signalled
                // that it wants the greeter to launch the live (demo) session by means of touching a file
                if (installer_mode) {
                    var demo_mode_file = File.new_for_path ("/var/lib/oculus-greeter/demo-mode");
                    if (demo_mode_file.query_exists ()) {
                        demo_mode_file.@delete ();
                        session = "pantheon-wayland";
                    } else {
                        session = "installer";
                    }
                }

                gsettings.set_string ("last-session-type", session);
                if (user_card != null && !Greeter.Application.lock_mode) {
                    user_card.user.set_session (session);
                }

                if (!Greeter.Application.lock_mode && !installer_mode) {
                    start_session_after_afterimage.begin (session);
                    return;
                }

                greetd_client.start_session_sync (session);

                if (Greeter.Application.lock_mode) {
                    application.quit ();
                }

                return;
            } catch (Error e) {
                show_start_session_error (e);
            }
        }

        // Start over so that the password can be tried again, but only if this attempt got as far as asking for it.
        // An attempt refused outright would be refused again, and calls us before authenticate () returns.
        var was_prompted = greetd_client.was_prompted;
        var message = take_error_message ();
        if (user_card != null && was_prompted) {
            try {
                greetd_client.authenticate (user_card.user.user_name);
            } catch (Error e) {
                critical (e.message);
            }
        }

        if (user_card != null) {
            if (!was_prompted) {
                // Shaking alone would suggest a typing mistake
                user_card.show_error (message ?? _("Unable to Log In"));
            } else if (message != null) {
                user_card.show_error (message);
            }
        }

        if (user_card != null) {
            user_card.end_migration ();
        }

        current_card.wrong_credentials ();

        carousel.interactive = true;
    }

    private async void load_users () requires (Act.UserManager.get_default ().is_loaded) {
        // Check if the installer is installed
        var installer_desktop = new DesktopAppInfo ("com.oculusdesktop.installer.desktop");
        if (installer_desktop != null) {
            installer_mode = true;
        }

        var users_list = Act.UserManager.get_default ().list_users ();
        if (Greeter.Application.lock_mode) {
            // Locking only ever shows the user who owns this session
            var current = GLib.Environment.get_user_name ();
            var only_current = new GLib.SList<unowned Act.User> ();
            foreach (unowned var u in users_list) {
                if (u.user_name == current) {
                    only_current.append (u);
                }
            }
            users_list = (owned) only_current;
        }

        if (users_list.length () > 0) {
            var previous_cards = user_cards.length;
            users_list.foreach (add_card);

            // user_added also fires for users that are not shown; leave the selection and focus alone
            if (previous_cards > 0 && user_cards.length == previous_cards) {
                return;
            }

            datetime_revealer.reveal_child = true;

            var user_to_select = gsettings.get_string ("last-user");

            unowned Greeter.UserCard selected = user_cards.peek_head ();
            foreach (unowned var card in user_cards.head) {
                if (card.user.user_name == user_to_select) {
                    selected = card;
                }
            }

            show_card (selected);
        } else if (!Greeter.Application.lock_mode) {
            datetime_revealer.reveal_child = false;

            /* We're not certain that scaling factor will change, but try to wait for GSD in case it does */
            Timeout.add (500, () => {
                try {
                    var initial_setup = AppInfo.create_from_commandline ("com.oculusdesktop.initial-setup", null, GLib.AppInfoCreateFlags.NONE);
                    initial_setup.launch (null, null);
                } catch (Error e) {
                    string error_text = _("Unable to Launch Initial Setup");
                    critical ("%s: %s", error_text, e.message);

                    var error_dialog = new Granite.MessageDialog.with_image_from_icon_name (
                        error_text,
                        _("Initial Setup creates your first user. Without it, you will not be able to log in and may need to reinstall the OS."),
                        "dialog-error",
                        Gtk.ButtonsType.CLOSE
                    );
                    error_dialog.show_error_details (e.message);
                    error_dialog.present ();
                    error_dialog.response.connect (error_dialog.destroy);
                }

                return Source.REMOVE;
            });
        }
    }

    /* The carousel cannot scroll to a card that has not been laid out, as when the accounts were there from the start */
    private void show_card (Greeter.UserCard card) {
        if (card.get_width () > 0) {
            carousel.scroll_to (card, true);
            return;
        }

        carousel.add_tick_callback (() => {
            if (card.get_width () == 0) {
                return Source.CONTINUE;
            }

            carousel.scroll_to (card, false);
            return Source.REMOVE;
        });
    }

    private void add_card (Act.User user) {
        // Every user_added reloads the whole list
        foreach (unowned var card in user_cards.head) {
            if (card.user.uid == user.uid) {
                return;
            }
        }

        var user_card = new Greeter.UserCard (user);

        var click_gesture = new Gtk.GestureClick ();
        click_gesture.pressed.connect ((gesture, n_press, x, y) => carousel.scroll_to (gesture.widget, true));
        user_card.add_controller (click_gesture);

        user_card.go_left.connect (() => {
            if (Gtk.StateFlags.DIR_LTR in get_state_flags ()) {
                go_previous ();
            } else {
                go_next ();
            }
        });
        user_card.go_right.connect (() => {
            if (Gtk.StateFlags.DIR_LTR in get_state_flags ()) {
                go_next ();
            } else {
                go_previous ();
            }
        });

        user_card.start_authentication.connect (do_connect_username);
        user_card.provide_credential.connect (do_connect);
        user_card.migration_answered.connect ((answer) => greetd_client.answer_migration.begin (answer));

        carousel.append (user_card);

        card_size_group.add_widget (user_card);
        user_cards.push_tail (user_card);
    }

    private void handle_page_changed (uint index) {
        cancel_authentication ();

        unowned var user_card = user_cards.peek_nth (index);
        if (user_card == null) {
            return;
        }

        current_card?.on_deselected ();

        current_user_card_index = (int) index;
        current_card = user_card;

        datetime_widget.is_24h = user_card.is_24h;

        // Restore the session this user last picked (stored in AccountsService)
        unowned var saved_session = user_card.user.get_session ();
        if (saved_session != null && saved_session != "") {
            var select_action = (GLib.SimpleAction?) application.lookup_action ("select-session");
            if (select_action != null && select_action.get_state_hint () != null) {
                var hint = select_action.get_state_hint ();
                GLib.Variant? val = null;
                string? name = null;
                var iter = hint.iterator ();
                while (iter.next ("{sv}", out name, out val)) {
                    if (val.get_string () == saved_session) {
                        select_action.set_state (val);
                        break;
                    }
                }
            }
        }

        user_card.show_error (null);
        user_card.on_selected ();
    }

    private void cancel_authentication () {
        if (greetd_client.in_authentication) {
            try {
                greetd_client.cancel_authentication ();
            } catch (Error e) {
                critical (e.message);
            }
        }
    }

    private void do_connect_username (string username) {
        cancel_authentication ();

        try {
            greetd_client.authenticate (username);
        } catch (Error e) {
            critical (e.message);
        }
    }

    private void do_connect (string credential) {
        // Before the reply is handled: a failed attempt makes the carousel interactive again
        carousel.interactive = false;

        try {
            // The attempt started when the card was selected may have been refused: try again now
            var user_card = current_card as Greeter.UserCard;
            if (user_card != null && !greetd_client.in_authentication) {
                greetd_client.authenticate (user_card.user.user_name);
                if (!greetd_client.in_authentication) {
                    return;
                }
            }

            greetd_client.respond (credential);
        } catch (Error e) {
            critical (e.message);
        }
    }

    private void go_previous () {
        if (!carousel.interactive) {
            return;
        }

        unowned Greeter.UserCard? next_card = user_cards.peek_nth (current_user_card_index - 1);
        if (next_card != null) {
            carousel.scroll_to (next_card, true);
        }
    }

    private void go_next () {
        if (!carousel.interactive) {
            return;
        }

        unowned Greeter.UserCard? next_card = user_cards.peek_nth (current_user_card_index + 1);
        if (next_card != null) {
            carousel.scroll_to (next_card, true);
        }
    }
}
