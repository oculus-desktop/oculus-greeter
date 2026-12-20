/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Who is agreeing: a list of the administrators, or a name field where the service sends none (an older image) */
public class Greeter.ApproverPicker : Gtk.Box {
    /* Enter was pressed in the name field, or a name was chosen */
    public signal void chosen ();

    private class Person : Object {
        public string name;
        public bool parent;
    }

    private string[] users = {};
    private Gtk.DropDown? dropdown = null;
    private Gtk.Entry? entry = null;

    /* Only parents can agree: a child's computer */
    public bool parents_only { get; private set; default = false; }

    public string user {
        owned get {
            return dropdown != null ? users[dropdown.selected] : entry.text;
        }
    }

    public ApproverPicker (EncryptOfferView.Approver[] approvers) {
        var people = new ListStore (typeof (Person));
        var parents = 0;
        foreach (var approver in approvers) {
            users += approver.user;
            people.append (new Person () { name = approver.name, parent = approver.parent });
            parents += approver.parent ? 1 : 0;
        }

        parents_only = parents > 0 && parents == approvers.length;

        if (approvers.length > 0) {
            dropdown = new Gtk.DropDown (people, null) {
                factory = rows (false),
                list_factory = rows (parents > 0),
                hexpand = true
            };
            dropdown.notify["selected"].connect (() => chosen ());
            dropdown.update_property (Gtk.AccessibleProperty.LABEL, _("Administrator"), -1);
            append (dropdown);
        } else {
            entry = new Gtk.Entry () { placeholder_text = _("Username"), hexpand = true };
            entry.activate.connect (() => chosen ());
            append (entry);
        }
    }

    /* A name, after the Screen Time & Limits icon for a parent. In a list with parents, the others keep its space,
     * so that names line up; the closed dropdown does not. */
    private static Gtk.ListItemFactory rows (bool keep_space) {
        var factory = new Gtk.SignalListItemFactory ();
        factory.setup.connect ((object) => {
            var icon = new Gtk.Image.from_icon_name ("com.oculusdesktop.settings.screentime-limits") {
                pixel_size = 24,
                tooltip_text = _("Parent")
            };
            var row = new Gtk.Box (HORIZONTAL, 6);
            row.append (icon);
            row.append (new Gtk.Label ("") { ellipsize = END, xalign = 0 });
            ((Gtk.ListItem) object).child = row;
        });
        factory.bind.connect ((object) => {
            var item = (Gtk.ListItem) object;
            var person = (Person) item.item;
            var icon = item.child.get_first_child ();
            icon.visible = keep_space || person.parent;
            icon.opacity = person.parent ? 1 : 0;
            icon.has_tooltip = person.parent;
            icon.update_property (Gtk.AccessibleProperty.LABEL, person.parent ? _("Parent") : "", -1);
            ((Gtk.Label) icon.get_next_sibling ()).label = person.name;
        });
        return factory;
    }

    public override bool grab_focus () {
        return dropdown != null ? dropdown.grab_focus () : entry.grab_focus ();
    }
}
