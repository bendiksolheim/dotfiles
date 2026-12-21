function rust-loc
    if not command -q tokei
        echo "rust-loc: tokei is not installed (cargo install tokei)" >&2
        return 1
    end

    set tmp (mktemp -d)
    for f in src/**.rs
        mkdir -p $tmp/(dirname $f)
        awk '/^[[:space:]]*#\[cfg\(test\)\]/ || /mod tests/ { exit } { print }' $f > $tmp/$f
    end
    tokei $tmp $argv
    rm -rf $tmp
end
