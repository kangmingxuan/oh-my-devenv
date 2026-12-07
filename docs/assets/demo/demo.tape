# Records the README demo inside the demo container.
Output "/out/demo.gif"

Set Shell bash
Set FontFamily "Maple Mono NF CN"
Set FontSize 20
Set Width 1280
Set Height 720
Set Padding 28
Set Theme "Molokai"
Set WindowBar Colorful
Set TypingSpeed 45ms
Set CursorBlink false

Hide
Type "export COLORTERM=truecolor PS1='~ $ '; cd ~; clear" Enter
Wait+Line /~ \$/
Show

# 1. Start from a clean shell with the README command.
Sleep 500ms
Type "chezmoi init --apply https://github.com/kangmingxuan/oh-my-devenv.git"
Sleep 400ms
Enter

# 2. Answer the interactive prompts (defaults for core stacks, 'n' for agents).
Wait+Screen@30s /Git author name/
Sleep 300ms
Type "Demo User" Enter

Wait+Screen /Git author email address/
Sleep 300ms
Type "demo@example.com" Enter

Wait+Screen /Install desktop baseline/
Sleep 350ms
Enter

Wait+Screen /Install Go toolchain stack/
Sleep 300ms
Enter

Wait+Screen /Install Node\.js toolchain stack/
Sleep 300ms
Enter

Wait+Screen /Install Python tools stack/
Sleep 300ms
Enter

Wait+Screen /Install AI agent CLI stack/
Sleep 350ms
Type "n" Enter

# Pause briefly on the startup banner before skipping middle hook logs.
Wait+Screen@30s /bootstrap your dev env at lightning speed/
Sleep 1500ms

# 3. Skip verbose install logs and land on the Hook 60 summary.
Hide
Wait+Line@180s /~ \$/
Show
Sleep 3500ms

# 4. Switch to the managed Zsh and confirm runtimes are ready.
Type "exec zsh -l"
Sleep 300ms
Enter
Sleep 500ms
Wait+Line@15s /➜/
Sleep 700ms

Type "python --version && node --version && go version"
Sleep 400ms
Enter
Sleep 500ms
Wait+Line@15s /➜/
Sleep 3500ms
