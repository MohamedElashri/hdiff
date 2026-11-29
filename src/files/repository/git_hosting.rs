use std::{collections::BTreeMap, path::Path};

use serde::Serialize;

use super::g;

#[derive(Serialize)]
pub(crate) struct HostedRemote {
    name: String,
    base: String,
    provider: Provider,
}

#[derive(Serialize)]
#[serde(rename_all = "lowercase")]
enum Provider {
    Github,
    Gitlab,
    Bitbucket,
}

impl Provider {
    fn named(name: &str) -> Option<Self> {
        match name.to_ascii_lowercase().as_str() {
            "github" => Some(Self::Github),
            "gitlab" => Some(Self::Gitlab),
            "bitbucket" => Some(Self::Bitbucket),
            _ => None,
        }
    }
}

#[derive(Default)]
struct RemoteConfig<'a> {
    url: Option<&'a str>,
    provider: Option<Provider>,
    web_url: Option<&'a str>,
}

pub(crate) fn hosted_remotes(root: &Path) -> Vec<HostedRemote> {
    let Ok(values) = g(
        root,
        &[
            "config",
            "--null",
            "--get-regexp",
            r"^remote\..*\.(url|hdiffprovider|hdiffweburl)$",
        ],
    ) else {
        return Vec::new();
    };
    let raw = String::from_utf8_lossy(&values.stdout);
    let mut settings = BTreeMap::<_, RemoteConfig<'_>>::new();
    for (key, value) in raw.split('\0').filter_map(|record| record.split_once('\n')) {
        let Some((name, property)) = key
            .strip_prefix("remote.")
            .and_then(|key| key.rsplit_once('.'))
        else {
            continue;
        };
        let remote = settings.entry(name).or_default();
        match property {
            "url" => {
                remote.url.get_or_insert(value);
            }
            "hdiffprovider" => remote.provider = Provider::named(value),
            "hdiffweburl" => remote.web_url = Some(value),
            _ => {}
        }
    }
    let mut remotes: Vec<_> = settings
        .into_iter()
        .filter_map(|(name, settings)| parse_remote(name, settings))
        .collect();
    remotes.sort_by(|a, b| (a.name != "origin", &a.name).cmp(&(b.name != "origin", &b.name)));
    remotes
}

fn parse_remote(name: &str, settings: RemoteConfig<'_>) -> Option<HostedRemote> {
    let url = settings.web_url.or(settings.url)?;
    let mut web_port = false;
    let (authority, project) = if let Some((scheme, value)) = url.split_once("://") {
        if !matches!(scheme, "https" | "http" | "ssh" | "git") {
            return None;
        }
        web_port = matches!(scheme, "https" | "http");
        if settings.web_url.is_some() && scheme != "https" {
            return None;
        }
        value.split_once('/')?
    } else {
        url.split_once(':')?
    };
    let authority = authority.rsplit('@').next()?;
    let (domain, port) = authority
        .split_once(':')
        .map_or((authority, None), |(domain, port)| (domain, Some(port)));
    let host = domain.to_ascii_lowercase();
    if host.is_empty()
        || !host
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.'))
    {
        return None;
    }
    let host = match host.as_str() {
        "ssh.github.com" => "github.com",
        "altssh.gitlab.com" => "gitlab.com",
        "altssh.bitbucket.org" => "bitbucket.org",
        host => host,
    };
    let provider = settings.provider.or_else(|| match host {
        "github.com" => Some(Provider::Github),
        "gitlab.com" => Some(Provider::Gitlab),
        "bitbucket.org" => Some(Provider::Bitbucket),
        _ => None,
    })?;
    let mut server = host.to_owned();
    if let Some(port) = port.filter(|_| web_port) {
        let port: u16 = port.parse().ok()?;
        if port != 443 {
            server.push_str(&format!(":{port}"));
        }
    }
    let project = project.trim_matches('/');
    let project = project.strip_suffix(".git").unwrap_or(project);
    let mut components = project.split('/');
    if components.clone().count() < 2
        || !components.all(|component| {
            !matches!(component, "" | "." | "..")
                && component
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.'))
        })
    {
        return None;
    }
    Some(HostedRemote {
        name: name.into(),
        base: format!("https://{server}/{project}"),
        provider,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detects_hosted_remotes_without_leaking_credentials() {
        let repo = tempfile::tempdir().unwrap();
        let root = repo.path();
        g(root, &["init", "-q"]).unwrap();
        for (name, url) in [
            ("origin", "https://secret:password@github.com/org/repo.git"),
            ("upstream", "git@gitlab.com:org/subgroup/repo.git"),
            ("fork", "ssh://git@altssh.bitbucket.org:443/org/repo.git"),
            ("spoof", "https://github.com.example.com/org/repo.git"),
            (
                "internal",
                "ssh://git@git.example.com:3022/group/subgroup/project.git",
            ),
        ] {
            g(root, &["remote", "add", name, url]).unwrap();
        }
        g(root, &["config", "remote.internal.hdiffProvider", "gitlab"]).unwrap();
        g(
            root,
            &[
                "config",
                "remote.internal.hdiffWebURL",
                "https://git.example.com:8443/group/subgroup/project",
            ],
        )
        .unwrap();
        let remotes = hosted_remotes(root);
        assert_eq!(
            remotes
                .iter()
                .map(|remote| remote.base.as_str())
                .collect::<Vec<_>>(),
            [
                "https://github.com/org/repo",
                "https://bitbucket.org/org/repo",
                "https://git.example.com:8443/group/subgroup/project",
                "https://gitlab.com/org/subgroup/repo",
            ]
        );
        assert_eq!(remotes[0].name, "origin");
    }
}
