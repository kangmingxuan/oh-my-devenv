using System;
using System.IO;

class Stub
{
    static int Main(string[] args)
    {
        Console.OutputEncoding = System.Text.Encoding.UTF8;
        string program = Path.GetFileNameWithoutExtension(Environment.GetCommandLineArgs()[0]);
        if (EcosystemStub.TryCompletion(program, args))
            return 0;
        if (program == "winget")
        {
            string action = null;
            if (args.Length == 7 && args[0] == "import" && args[1] == "--import-file" &&
                File.Exists(args[2]) && args[3] == "--no-upgrade" && args[4] == "--accept-package-agreements" &&
                args[5] == "--accept-source-agreements" && args[6] == "--disable-interactivity")
                action = "import";
            if (args.Length == 7 && args[0] == "export" && args[1] == "--output" &&
                args[3] == "--source" && args[4] == "winget" && args[5] == "--accept-source-agreements" &&
                args[6] == "--disable-interactivity")
            {
                File.Copy(Environment.GetEnvironmentVariable("OH_MY_DEVENV_TEST_WINGET_MANIFEST"), args[2]);
                action = "export";
            }
            if (action == null)
                return 96;
            File.AppendAllText(Environment.GetEnvironmentVariable("OH_MY_DEVENV_TEST_WINGET_LOG"), action + "\n");
            Console.WriteLine("WinGet fixture: " + action);
            return 0;
        }
        if (program == "mise" || program == "go" || program == "uv" || program == "python")
            return EcosystemStub.Run(program, args);
        if (program == "oh-my-posh")
        {
            if (args.Length != 4 || args[0] != "init" || args[1] != "pwsh" ||
                args[2] != "--config" || !File.Exists(args[3]))
                return 95;
            string configPath = Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes(args[3]));
            Console.WriteLine("$env:POSH_CONFIG = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('" + configPath + "'))");
            Console.WriteLine("$env:POSH_SESSION_ID = 'fixture'");
            Console.WriteLine("function prompt { 'Oh My Posh fixture> ' }");
            return 0;
        }
        if (program == "fzf" || program == "zoxide")
        {
            Console.WriteLine("# Fixture shell initialization");
            return 0;
        }
        if (program != "ssh")
            return 97;
        if (args.Length == 1 && args[0] == "-V")
        {
            Console.Error.WriteLine("OpenSSH fixture");
            return 0;
        }
        if (args.Length != 3 || args[0] != "-v" || args[1] != "-G" || !args[2].EndsWith(".invalid"))
            return 98;
        string config = Path.Combine(Environment.GetEnvironmentVariable("OH_MY_DEVENV_TEST_HOME"), ".ssh", "config");
        Console.Error.WriteLine("debug1: Reading configuration data " + config.Replace("\\", "\\\\"));
        return 0;
    }
}
