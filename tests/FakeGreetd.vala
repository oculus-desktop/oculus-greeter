/*
 * SPDX-License-Identifier: GPL-2.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

// A scripted greetd on a socket: answers in the order expected, "success" once there is nothing left to say

class FakeGreetd : Object {
    private Socket listener;
    private Mutex mutex = Mutex ();
    private Queue<string> replies = new Queue<string> ();
    private GenericArray<string> requests = new GenericArray<string> ();
    private int stopped = 0;

    public FakeGreetd (string path) throws Error {
        listener = new Socket (SocketFamily.UNIX, SocketType.STREAM, SocketProtocol.DEFAULT);
        listener.bind (new UnixSocketAddress (path), true);
        listener.listen ();
        new Thread<void*> ("greetd", serve);
    }

    // Ends the wait for another caller
    public void stop () {
        AtomicInt.set (ref stopped, 1);
        try {
            listener.shutdown (true, true);
        } catch (Error e) {
            error ("%s", e.message);
        }
    }

    public void expect (string reply) {
        mutex.lock ();
        replies.push_tail (reply);
        mutex.unlock ();
    }

    // What has been asked since the last time, as compact JSON
    public string[] take () {
        mutex.lock ();
        string[] result = {};
        foreach (unowned var request in requests.data) {
            result += request;
        }
        requests.remove_range (0, requests.length);
        mutex.unlock ();
        return result;
    }

    private bool read_all (Socket socket, uint8[] buffer) throws Error {
        size_t done = 0;
        while (done < buffer.length) {
            var n = socket.receive (buffer[done:buffer.length]);
            if (n <= 0) {
                return false;
            }
            done += n;
        }
        return true;
    }

    private void* serve () {
        try {
            while (true) {
                var client = listener.accept ();
                while (true) {
                    var header = new uint8[4];
                    if (!read_all (client, header)) {
                        break;
                    }
                    var body = new uint8[*((uint32*) header) + 1];
                    body.length--;
                    if (!read_all (client, body)) {
                        break;
                    }
                    mutex.lock ();
                    requests.add (((string) body).substring (0, body.length));
                    var reply = replies.pop_head () ?? """{"type":"success"}""";
                    mutex.unlock ();
                    var length = (uint32) reply.length;
                    *((uint32*) header) = length;
                    client.send (header);
                    client.send (reply.data);
                }
            }
        } catch (Error e) {
            if (AtomicInt.get (ref stopped) == 0) {
                warning ("fake greetd: %s", e.message);
            }
        }
        return null;
    }
}

string secret (string text) {
    return """{"type":"auth_message","auth_message_type":"secret","auth_message":"%s"}""".printf (text);
}

string info (string text) {
    return """{"type":"auth_message","auth_message_type":"info","auth_message":"%s"}""".printf (text);
}
