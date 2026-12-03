/*
 * SPDX-License-Identifier: GPL-2.0-or-later
 * Minimal threaded PAM conversation helper for the in-session lock mode.
 * Callbacks are always invoked on the main thread context (via g_idle_add).
 */
#pragma once

#include <glib.h>

G_BEGIN_DECLS

/* style: 0 = prompt (secret), 1 = prompt (visible), 2 = info, 3 = error */
typedef void (*GreeterPamMessageFunc) (const char *text, int style);
typedef void (*GreeterPamDoneFunc)    (gboolean success);

void greeter_pam_start   (const char            *service,
                          const char            *user,
                          GreeterPamMessageFunc  message_func,
                          GreeterPamDoneFunc     done_func);
void greeter_pam_respond (const char *response);
void greeter_pam_cancel  (void);

G_END_DECLS
