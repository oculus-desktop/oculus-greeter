/*
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "pam-helper.h"

#include <security/pam_appl.h>
#include <string.h>

typedef struct {
    gchar *service;
    gchar *user;
    GreeterPamMessageFunc message_func;
    GreeterPamDoneFunc done_func;
} Job;

static GMutex lock;
static GCond cond;
static gchar *pending_response = NULL;
static gboolean have_response = FALSE;
static gboolean cancelled = FALSE;
static gboolean running = FALSE;

typedef struct {
    GreeterPamMessageFunc func;
    gchar *text;
    int style;
} MessageData;

static gboolean
emit_message (gpointer data)
{
    MessageData *m = data;
    m->func (m->text, m->style);
    g_free (m->text);
    g_free (m);
    return G_SOURCE_REMOVE;
}

typedef struct {
    GreeterPamDoneFunc func;
    gboolean success;
} DoneData;

static gboolean
emit_done (gpointer data)
{
    DoneData *d = data;
    d->func (d->success);
    g_free (d);
    return G_SOURCE_REMOVE;
}

static void
post_message (Job *job, const char *text, int style)
{
    MessageData *m = g_new0 (MessageData, 1);
    m->func = job->message_func;
    m->text = g_strdup (text);
    m->style = style;
    g_idle_add (emit_message, m);
}

static int
conv (int n, const struct pam_message **msgs, struct pam_response **resps, void *appdata)
{
    Job *job = appdata;
    struct pam_response *r = calloc (n, sizeof (struct pam_response));
    if (r == NULL) {
        return PAM_BUF_ERR;
    }

    for (int i = 0; i < n; i++) {
        switch (msgs[i]->msg_style) {
            case PAM_PROMPT_ECHO_OFF:
            case PAM_PROMPT_ECHO_ON:
                g_mutex_lock (&lock);
                /* The answer can be here first: an attempt started on Enter is given the password
                 * at once. Then there is nothing to ask. */
                if (!have_response) {
                    post_message (job, msgs[i]->msg, msgs[i]->msg_style == PAM_PROMPT_ECHO_OFF ? 0 : 1);
                }
                while (!have_response && !cancelled) {
                    g_cond_wait (&cond, &lock);
                }

                if (cancelled) {
                    g_mutex_unlock (&lock);
                    goto fail;
                }

                r[i].resp = strdup (pending_response != NULL ? pending_response : "");
                g_clear_pointer (&pending_response, g_free);
                have_response = FALSE;
                g_mutex_unlock (&lock);
                break;
            case PAM_TEXT_INFO:
                post_message (job, msgs[i]->msg, 2);
                break;
            case PAM_ERROR_MSG:
                post_message (job, msgs[i]->msg, 3);
                break;
            default:
                goto fail;
        }
    }

    *resps = r;
    return PAM_SUCCESS;

fail:
    for (int i = 0; i < n; i++) {
        if (r[i].resp != NULL) {
            memset (r[i].resp, 0, strlen (r[i].resp));
            free (r[i].resp);
        }
    }
    free (r);
    return PAM_CONV_ERR;
}

static gpointer
worker (gpointer data)
{
    Job *job = data;
    struct pam_conv pc = { conv, job };
    pam_handle_t *h = NULL;
    int rc = pam_start (job->service, job->user, &pc, &h);
    gboolean ok = FALSE;

    if (rc == PAM_SUCCESS) {
        /* Unlocking only has to prove that the person at the keyboard knows the password of the
         * user who owns this already-running session. Account management (password expiry,
         * nologin, access times, ...) is enforced when the session is created, like other screen
         * lockers (swaylock, gtklock) do, and running it here as an unprivileged user only adds
         * ways to fail to unlock. */
        rc = pam_authenticate (h, 0);
        ok = (rc == PAM_SUCCESS);
        if (!ok) {
            g_message ("pam_authenticate (%s) failed: %s", job->service, pam_strerror (h, rc));
            if (rc != PAM_AUTH_ERR && rc != PAM_MAXTRIES) {
                post_message (job, pam_strerror (h, rc), 3);
            }
        }
        pam_end (h, rc);
    }

    DoneData *d = g_new0 (DoneData, 1);
    d->func = job->done_func;
    d->success = ok;

    g_mutex_lock (&lock);
    running = FALSE;
    g_mutex_unlock (&lock);

    g_idle_add (emit_done, d);

    g_free (job->service);
    g_free (job->user);
    g_free (job);
    return NULL;
}

void
greeter_pam_start (const char *service, const char *user, GreeterPamMessageFunc message_func, GreeterPamDoneFunc done_func)
{
    g_mutex_lock (&lock);
    if (running) {
        g_mutex_unlock (&lock);
        return;
    }
    running = TRUE;
    cancelled = FALSE;
    have_response = FALSE;
    g_clear_pointer (&pending_response, g_free);
    g_mutex_unlock (&lock);

    Job *job = g_new0 (Job, 1);
    job->service = g_strdup (service);
    job->user = g_strdup (user);
    job->message_func = message_func;
    job->done_func = done_func;

    GThread *t = g_thread_new ("greeter-pam", worker, job);
    g_thread_unref (t);
}

void
greeter_pam_respond (const char *response)
{
    g_mutex_lock (&lock);
    g_free (pending_response);
    pending_response = g_strdup (response);
    have_response = TRUE;
    g_cond_signal (&cond);
    g_mutex_unlock (&lock);
}

void
greeter_pam_cancel (void)
{
    g_mutex_lock (&lock);
    cancelled = TRUE;
    g_cond_signal (&cond);
    g_mutex_unlock (&lock);
}
