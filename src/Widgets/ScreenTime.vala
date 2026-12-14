/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* Oculus Desktop: when an account's screen time is up, says so and lets a child ask a parent for more
 * (oculus-desktop/oculus-family). Without the service there is nothing to show. */
public class Greeter.ScreenTime : Gtk.Box {
    private const int[] MINUTES = { 15, 30, 60, 0 };

    public signal void out_of_time (string reason);
    public signal void time_given ();

    public string user_name { get; construct; }

    private Gtk.MenuButton button;
    private Gtk.Label label;
    private Gtk.Popover popover;
    private uint timeout = 0;
    private bool was_out = false;

    public ScreenTime (string user_name) {
        Object (user_name: user_name);
    }

    construct {
        var choices = new Gtk.Box (VERTICAL, 0);
        foreach (var minutes in MINUTES) {
            var text = minutes == 0 ? _("The rest of the day")
                                    : ngettext ("%d more minute", "%d more minutes", minutes).printf (minutes);
            var choice = new Gtk.Button () {
                child = new Gtk.Label (text) { xalign = 0 }
            };
            choice.add_css_class (Granite.STYLE_CLASS_FLAT);
            var asked = minutes;
            choice.clicked.connect (() => ask.begin (asked));
            choices.append (choice);
        }
        popover = new Gtk.Popover () {
            child = choices
        };

        label = new Gtk.Label (null);
        button = new Gtk.MenuButton () {
            popover = popover,
            halign = CENTER
        };
        // Its own child: a button with only a label gets the themed menu icon
        button.child = label;

        orientation = VERTICAL;
        spacing = 6;
        margin_top = 12;
        visible = false;
        append (button);
    }

    /* Keeps looking while the account is selected: a parent may answer at any moment */
    public void start () {
        stop ();
        // Selecting the card again cleared what it said
        was_out = false;
        check.begin ();
        timeout = Timeout.add_seconds (5, () => {
            check.begin ();
            return Source.CONTINUE;
        });
    }

    public void stop () {
        if (timeout != 0) {
            Source.remove (timeout);
            timeout = 0;
        }
    }

    private async Variant call (string method, Variant parameters, VariantType? reply_type) throws Error {
        var bus = yield Bus.get (SYSTEM);
        return yield bus.call (
            "com.oculusdesktop.Family1", "/com/oculusdesktop/Family1", "com.oculusdesktop.Family1",
            method, parameters, reply_type, NONE, -1
        );
    }

    private async void check () {
        try {
            var reply = yield call ("GetTimeStatus", new Variant ("(s)", user_name), new VariantType ("(s)"));
            string json;
            reply.get ("(s)", out json);
            var parser = new Json.Parser ();
            parser.load_from_data (json);
            var status = parser.get_root ().get_object ();

            if (status.get_boolean_member ("allowed")) {
                visible = false;
                if (was_out) {
                    was_out = false;
                    time_given ();
                }
                return;
            }

            if (!was_out) {
                was_out = true;
                out_of_time (status.get_string_member ("reason"));
            }

            var waiting = status.get_string_member ("request") == "waiting";
            label.label = waiting ? _("Asked a Parent") : _("Ask for More Time");
            button.sensitive = !waiting;
            visible = status.get_boolean_member ("can-ask");
        } catch (Error e) {
            debug ("Screen time: %s", e.message);
            visible = false;
        }
    }

    private async void ask (int minutes) {
        popover.popdown ();
        button.sensitive = false;
        try {
            yield call ("AskTime", new Variant ("(si)", user_name, minutes), null);
        } catch (Error e) {
            warning ("Could not ask for more time: %s", e.message);
        }
        yield check ();
    }
}
