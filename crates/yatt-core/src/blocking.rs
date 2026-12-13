//! What is shut off while a work phase runs. Only the rules live here, so
//! every platform shares them; shutting a tab or an app is the host's job.

use std::fs;
use std::path::Path;

use serde_json::{json, Value};

use crate::{storage, Board, CoreError};

/// The rules, kept in `blocking.json` next to the settings.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct BlockRules {
    pub enabled: bool,
    /// Domains; each covers its subdomains too.
    pub sites: Vec<String>,
    /// The platform's own app ids (bundle ids on macOS).
    pub apps: Vec<String>,
}

/// The host of an address or of what a person typed: no scheme, path, port
/// or `www.`.
pub fn host(address: &str) -> String {
    let text = address.trim().to_lowercase();
    let rest = match text.split_once("://") {
        Some((scheme, rest)) if scheme == "http" || scheme == "https" => rest,
        Some(_) => return String::new(),
        None => &text,
    };
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    let host = authority.rsplit('@').next().unwrap_or("");
    let host = host.split(':').next().unwrap_or("").trim_end_matches('.');
    host.strip_prefix("www.").unwrap_or(host).to_string()
}

impl BlockRules {
    pub fn blocks_site(&self, address: &str) -> bool {
        let host = host(address);
        self.sites.iter().map(|s| self::host(s)).any(|site| {
            !site.is_empty()
                && (host == site || host.strip_suffix(&site).is_some_and(|head| head.ends_with('.')))
        })
    }

    fn load(path: &Path) -> Self {
        let Some(value) = fs::read(path).ok().and_then(|b| serde_json::from_slice::<Value>(&b).ok())
        else {
            return Self::default();
        };
        let list = |key: &str| {
            value[key]
                .as_array()
                .map(|a| a.iter().filter_map(|v| v.as_str().map(String::from)).collect())
                .unwrap_or_default()
        };
        Self {
            enabled: value["enabled"].as_bool().unwrap_or(false),
            sites: list("sites"),
            apps: list("apps"),
        }
    }
}

impl Board {
    pub fn block_rules(&self) -> BlockRules {
        BlockRules::load(&self.root.join("blocking.json"))
    }

    pub fn set_block_rules(&mut self, rules: &BlockRules) -> Result<(), CoreError> {
        let path = self.root.join("blocking.json");
        let tmp = path.with_extension("json.tmp");
        let body = json!({ "enabled": rules.enabled, "sites": rules.sites, "apps": rules.apps });
        fs::write(&tmp, body.to_string()).map_err(storage)?;
        fs::rename(&tmp, &path).map_err(storage)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_domain_covers_its_subdomains_and_nothing_else() {
        let rules = BlockRules {
            enabled: true,
            sites: vec!["https://www.YouTube.com/feed".into(), "vk.com".into(), " ".into()],
            apps: vec![],
        };
        for hit in ["https://youtube.com/watch?v=1", "http://m.youtube.com:80", "vk.com"] {
            assert!(rules.blocks_site(hit), "{hit}");
        }
        for miss in ["https://notvk.com", "https://vk.com.evil.ru", "https://a.ru/?u=vk.com", "chrome://newtab", ""] {
            assert!(!rules.blocks_site(miss), "{miss}");
        }
    }
}
