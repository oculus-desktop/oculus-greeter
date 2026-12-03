[CCode (cheader_filename = "pam-helper.h")]
namespace GreeterPam {
    [CCode (cname = "GreeterPamMessageFunc", has_target = false)]
    public delegate void MessageFunc (string text, int style);

    [CCode (cname = "GreeterPamDoneFunc", has_target = false)]
    public delegate void DoneFunc (bool success);

    [CCode (cname = "greeter_pam_start")]
    public void start (string service, string user, MessageFunc message_func, DoneFunc done_func);

    [CCode (cname = "greeter_pam_respond")]
    public void respond (string response);

    [CCode (cname = "greeter_pam_cancel")]
    public void cancel ();
}
