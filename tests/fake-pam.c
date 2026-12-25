/*
 * SPDX-License-Identifier: GPL-2.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 *
 * Stands in for pam-helper.c, so that the lock screen's tests never authenticate anyone for real. It notes what it
 * was asked and lets the test say what PAM would have.
 */

#include "pam-helper.h"

static GString *calls;
static GreeterPamMessageFunc message_callback;
static GreeterPamDoneFunc done_callback;

static void
note (const char *what, const char *detail)
{
  if (calls == NULL)
    calls = g_string_new (NULL);
  g_string_append_printf (calls, "%s %s\n", what, detail);
}

void
greeter_pam_start (const char *service, const char *user, GreeterPamMessageFunc message_func,
                   GreeterPamDoneFunc done_func)
{
  g_autofree char *detail = g_strdup_printf ("%s %s", service, user);

  message_callback = message_func;
  done_callback = done_func;
  note ("start", detail);
}

void
greeter_pam_respond (const char *response)
{
  note ("respond", response);
}

void
greeter_pam_cancel (void)
{
  note ("cancel", "");
}

/* What was asked since the last time; free with g_free */
char *
fake_pam_take (void)
{
  char *taken = g_strdup (calls != NULL ? calls->str : "");

  if (calls != NULL)
    g_string_truncate (calls, 0);
  return taken;
}

void
fake_pam_say (const char *text, int style)
{
  message_callback (text, style);
}

void
fake_pam_finish (gboolean success)
{
  done_callback (success);
}
