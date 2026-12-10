use std::fmt::Display;
use tree_sitter::{Node, Parser, Tree};

pub type Result<T> = std::result::Result<T, String>;

pub fn error(node: Node<'_>, message: impl Display) -> String {
    let pos = node.start_position();
    format!("{}:{}: {message}", pos.row + 1, pos.column + 1)
}

pub fn parse(source: &str) -> Result<Tree> {
    let mut parser = Parser::new();
    parser.set_language(&tree_sitter_r::LANGUAGE.into()).map_err(|err| err.to_string())?;
    let tree = parser.parse(source, None).ok_or("could not parse R source")?;
    let mut node = tree.root_node();
    if node.has_error() {
        while let Some(child) = (0..node.child_count())
            .filter_map(|i| node.child(i))
            .find(|n| n.has_error() || n.is_missing())
        {
            if node.is_error() {
                break;
            }
            node = child;
        }
        return Err(error(node, "invalid R syntax"));
    }
    Ok(tree)
}

pub fn field<'a>(node: Node<'a>, name: &str) -> Result<Node<'a>> {
    node.child_by_field_name(name).ok_or_else(|| error(node, format!("missing {name}")))
}

#[derive(Clone, Copy)]
pub struct Source<'a>(pub &'a str);

#[derive(Clone, Copy)]
pub struct Arg<'a> {
    pub name: Option<&'a str>,
    pub value: Node<'a>,
}

impl<'a> Arg<'a> {
    pub fn positional(self) -> Result<Node<'a>> {
        if let Some(name) = self.name {
            return Err(error(self.value, format!("unsupported named argument {name}")));
        }
        Ok(self.value)
    }
}

pub struct Call<'a> {
    pub package: Option<&'a str>,
    pub name: &'a str,
    pub args: Vec<Arg<'a>>,
}

impl<'a> Source<'a> {
    pub fn text(self, node: Node<'_>) -> &'a str {
        &self.0[node.byte_range()]
    }

    pub fn name(self, node: Node<'_>) -> Result<&'a str> {
        let text = self.text(node);
        match node.kind() {
            "identifier" | "string" if !text.contains('\\') => {
                if text.starts_with(['`', '\'', '"']) {
                    Ok(&text[1..text.len() - 1])
                } else if text.starts_with(['r', 'R']) && node.kind() == "string" {
                    Err(error(node, "raw strings are not supported"))
                } else {
                    Ok(text)
                }
            }
            _ => Err(error(node, "expected an identifier or a string without escapes")),
        }
    }

    pub fn call(self, node: Node<'a>) -> Result<Call<'a>> {
        if node.kind() != "call" {
            return Err(error(node, "expected a function call"));
        }
        let function = field(node, "function")?;
        let (package, name) = match function.kind() {
            "namespace_operator" if self.text(field(function, "operator")?) == "::" => {
                (Some(self.name(field(function, "lhs")?)?), self.name(field(function, "rhs")?)?)
            }
            "identifier" => (None, self.name(function)?),
            _ => return Err(error(function, "expected a function name")),
        };
        let arguments = field(node, "arguments")?;
        let mut cursor = arguments.walk();
        let mut args = Vec::new();
        let mut need_argument = true;
        for item in arguments.named_children(&mut cursor) {
            match item.kind() {
                "comment" => (),
                "comma" if !need_argument => need_argument = true,
                "argument" if need_argument => {
                    let name =
                        item.child_by_field_name("name").map(|n| self.name(n)).transpose()?;
                    args.push(Arg { name, value: field(item, "value")? });
                    need_argument = false;
                }
                _ => return Err(error(item, "missing or unsupported argument")),
            }
        }
        if need_argument && !args.is_empty() {
            return Err(error(arguments, "missing argument after comma"));
        }
        Ok(Call { package, name, args })
    }
}
