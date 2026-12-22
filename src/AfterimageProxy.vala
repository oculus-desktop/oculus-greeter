/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

[DBus (name = "com.oculusdesktop.gala.Afterimage")]
public interface Greeter.AfterimageProxy : GLib.Object {
    /** True when the screen is being held for the session; false when it is not (the login goes on either way) */
    public abstract async bool prepare () throws DBusError, IOError;

    /** The session has been started: the compositor may exit now, which is what greetd waits for */
    public abstract async void finish_greeter () throws DBusError, IOError;
}
