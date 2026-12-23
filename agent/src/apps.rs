//! Which programs the page may offer: ordinary .desktop files in /etc/applications.

use std::{fs, path::Path};

#[derive(Debug, PartialEq)]
pub struct App {
    pub id: String,
    pub name: String,
    pub comment: String,
    pub exec: String,
    /// Our own key, X-MinSize=COLSxROWS: the page shrinks the text rather than go below it
    pub min_size: String,
}

impl App {
    /// The process name to expect: `vim` for `Exec=/usr/bin/vim -p`
    pub fn command(&self) -> &str {
        let first = self.exec.split(' ').next().unwrap_or_default();
        first.rsplit('/').next().unwrap_or_default()
    }
}

fn parse(id: &str, text: &str) -> Option<App> {
    let (mut name, mut comment, mut exec, mut min_size) = (None, String::new(), None, String::new());
    let mut inside = false;
    for line in text.lines().map(str::trim) {
        if line.starts_with('[') {
            inside = line == "[Desktop Entry]";
        } else if let (true, Some((key, value))) = (inside, line.split_once('=')) {
            let value = value.trim().replace(['\t', '\r'], " ");
            match key.trim() {
                "Name" => name = Some(value),
                "Comment" => comment = value,
                "X-MinSize" => min_size = value,
                // %f, %U and friends are for files dropped on an icon
                "Exec" => {
                    let words: Vec<_> = value.split_whitespace().filter(|w| !(w.len() == 2 && w.starts_with('%'))).collect();
                    exec = Some(words.join(" "));
                }
                "NoDisplay" | "Hidden" if value == "true" => return None,
                _ => {}
            }
        }
    }
    Some(App { id: id.into(), name: name?, comment, exec: exec.filter(|e| !e.is_empty())?, min_size })
}

pub fn load(dir: &Path) -> Vec<App> {
    let mut apps: Vec<App> = fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|entry| {
            let path = entry.path();
            if path.extension()? != "desktop" {
                return None;
            }
            parse(path.file_stem()?.to_str()?, &fs::read_to_string(&path).ok()?)
        })
        .collect();
    apps.sort_by(|a, b| a.id.cmp(&b.id));
    apps
}

pub fn listing(apps: &[App]) -> String {
    apps.iter().map(|a| format!("{}\t{}\t{}\t{}\n", a.id, a.name, a.comment, a.min_size)).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_a_desktop_file() {
        let app = parse("vim", "# hi\n[Desktop Entry]\nType=Application\nName=Vim\nComment=Edit text\nExec=vim -p %F\nX-MinSize=80x24\n[Desktop Action x]\nName=No\n").unwrap();
        assert_eq!(app, App { id: "vim".into(), name: "Vim".into(), comment: "Edit text".into(), exec: "vim -p".into(), min_size: "80x24".into() });
    }

    #[test]
    fn knows_its_process_name() {
        let app = |exec| App { id: "a".into(), name: "A".into(), comment: String::new(), exec: String::from(exec), min_size: String::new() };
        assert_eq!(app("hx").command(), "hx");
        assert_eq!(app("/usr/bin/vim -p a/b").command(), "vim");
    }

    #[test]
    fn skips_hidden_and_broken_ones() {
        assert_eq!(parse("a", "[Desktop Entry]\nName=A\nExec=a\nNoDisplay=true"), None);
        assert_eq!(parse("a", "[Desktop Entry]\nName=A"), None);
        assert_eq!(parse("a", "Name=A\nExec=a"), None);
        assert_eq!(parse("a", "[Desktop Entry]\nName=A\nExec=%f"), None);
    }

    #[test]
    fn a_tab_cannot_forge_a_column() {
        let app = parse("a", "[Desktop Entry]\nName=A\tB\nExec=a").unwrap();
        assert_eq!(listing(&[app]), "a\tA B\t\t\n");
    }
}
