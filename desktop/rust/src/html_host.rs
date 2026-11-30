use scraper::{Html, Selector};
use std::collections::HashMap;

/// Per-call HTML DOM handle table backing `host.html.parse` / `select` / `text` / `attr`.
#[derive(Default)]
pub struct HtmlSession {
    next_id: i64,
    nodes: HashMap<i64, String>,
}

impl HtmlSession {
    pub fn reset(&mut self) {
        self.next_id = 0;
        self.nodes.clear();
    }

    pub fn parse(&mut self, html: &str) -> i64 {
        self.next_id += 1;
        let id = self.next_id;
        self.nodes.insert(id, html.to_string());
        id
    }

    pub fn select(&mut self, id: i64, query: &str, first: bool) -> Result<Vec<i64>, String> {
        let Some(src) = self.nodes.get(&id).cloned() else {
            return Ok(Vec::new());
        };
        let selector = Selector::parse(query).map_err(|_| format!("CSS 选择器无效：{}", query))?;
        let doc = Html::parse_fragment(&src);
        let mut out = Vec::new();
        for el in doc.select(&selector) {
            self.next_id += 1;
            let nid = self.next_id;
            self.nodes.insert(nid, el.html());
            out.push(nid);
            if first {
                break;
            }
        }
        Ok(out)
    }

    pub fn text(&self, id: i64) -> String {
        let Some(src) = self.nodes.get(&id) else {
            return String::new();
        };
        let doc = Html::parse_fragment(src);
        doc.root_element().text().collect::<Vec<_>>().join("").trim().to_string()
    }

    pub fn html(&self, id: i64, outer: bool) -> String {
        let Some(src) = self.nodes.get(&id) else {
            return String::new();
        };
        if outer {
            return src.clone();
        }
        let doc = Html::parse_fragment(src);
        if let Some(child) = doc.root_element().first_child() {
            if let Some(el) = scraper::ElementRef::wrap(child) {
                return el.inner_html();
            }
        }
        src.clone()
    }

    pub fn attr(&self, id: i64, name: &str) -> Option<String> {
        let src = self.nodes.get(&id)?;
        let doc = Html::parse_fragment(src);
        if let Some(child) = doc.root_element().first_child() {
            if let Some(el) = scraper::ElementRef::wrap(child) {
                return el.value().attr(name).map(|v| v.to_string());
            }
        }
        None
    }
}
