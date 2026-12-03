if status is-interactive
    # Commands to run in interactive sessions can go here
end

export PATH="$HOME/dotfiles/bin:$PATH"

set -gx GTK_THEME Adwaita:dark
set -gx XCURSOR_THEME Adwaita
set -gx XCURSOR_SIZE 24

set -gx EDITOR nvim
set -gx PAGER less
set -gx MANPAGER less

function f
    set tmp (mktemp -t "yazi-cwd.XXXXXX")
    yazi $argv --cwd-file="$tmp"
    if read -z cwd <"$tmp"; and [ -n "$cwd" ]; and [ "$cwd" != "$PWD" ]
        builtin cd -- "$cwd"
    end
    rm -f -- "$tmp"
end

# Abbreviations

if type -q eza
    alias ls="eza --icons --git"
    alias l="eza --icons -l --git --no-user --no-permissions"
end

alias vi="nvim"
alias tex="tectonic -X"
alias pylab="uv run --with numpy --with matplotlib --with scipy --with sympy --with pandas --with ipython ipython --pylab --no-banner"

alias gs="git status --short"
alias gd="git diff"
alias ga="git add"
alias gc="git commit"

alias gp="git push"
alias gu="git pull"

alias gl="git log"
alias gb="git branch"
alias gco="git checkout"

alias gi="git init"
alias gcl="git clone"

abbr d docker
abbr dc "docker compose"

alias nixup="sudo nixos-rebuild switch --flake ~/dotfiles/nixos#iodine-nix"
alias nd="nix develop --command $SHELL"

alias edot='$EDITOR $(fzf --walker-root ~/dotfiles)'

if type -q starship
  starship init fish | source
  enable_transience
end

if type -q zoxide
  zoxide init fish | source
end

if test -f ~/.profile.fish
  source ~/.profile.fish
end

if test -f ~/.local/share/bob/env/env.fish
    source ~/.local/share/bob/env/env.fish
end

# ZVM
set -gx ZVM_INSTALL "$HOME/.zvm/self"
set -gx PATH $PATH "$HOME/.zvm/bin"
set -gx PATH $PATH "$ZVM_INSTALL/"

# uv
fish_add_path "/home/aln/.local/bin"

if set -q NVIM
    fish_add_path --move --prepend --path ~/.local/share/nvim/shims
end
