use crate::syntax::{error, field, parse, Arg, Call, Result, Source};
use dplyr::{
    asc, desc, read_csv_with, write_csv_with, CsvReadOptions, Frame, NullValues, RExpr, Sort,
};
use std::collections::{HashMap, HashSet};
use tree_sitter::Node;

pub fn run(source: &str) -> Result<()> {
    let tree = parse(source)?;
    let mut script =
        Script { source: Source(source), tables: HashMap::new(), libraries: HashSet::new() };
    let root = tree.root_node();
    let mut cursor = root.walk();
    for node in root.named_children(&mut cursor).filter(|n| n.kind() != "comment") {
        script.statement(node)?;
    }
    Ok(())
}

struct Script<'a> {
    source: Source<'a>,
    tables: HashMap<&'a str, Frame>,
    libraries: HashSet<&'a str>,
}

impl<'a> Script<'a> {
    fn statement(&mut self, node: Node<'a>) -> Result<()> {
        if node.kind() == "binary_operator" && self.source.text(field(node, "operator")?) == "<-" {
            let lhs = field(node, "lhs")?;
            if lhs.kind() != "identifier" {
                return Err(error(lhs, "assignment target must be a table name"));
            }
            let name = self.source.name(lhs)?;
            let rhs = field(node, "rhs")?;
            let table = self.table(rhs)?;
            let groups = table.group_vars().to_vec();
            let table = Frame::new(table.collect().map_err(|err| error(rhs, err))?);
            self.tables
                .insert(name, if groups.is_empty() { table } else { table.group_by(groups) });
        } else if node.kind() == "call" {
            let call = self.source.call(node)?;
            if call.name == "library" && matches!(call.package, None | Some("base")) {
                let [arg] = call.args.as_slice() else {
                    return Err(error(node, "library expects one package name"));
                };
                let package = self.source.name(arg.positional()?)?;
                if !matches!(package, "dplyr" | "readr" | "magrittr") {
                    return Err(error(node, format!("unsupported library: {package}")));
                }
                self.libraries.insert(package);
            } else {
                self.show(node, self.call(node, call, None, true)?)?;
            }
        } else {
            self.show(node, self.eval(node, true)?)?;
        }
        Ok(())
    }

    fn show(&self, node: Node<'_>, table: Option<Frame>) -> Result<()> {
        if let Some(table) = table {
            println!("{}", table.collect().map_err(|err| error(node, err))?);
        }
        Ok(())
    }

    fn table(&self, node: Node<'a>) -> Result<Frame> {
        self.eval(node, false)?.ok_or_else(|| error(node, "expected a table"))
    }

    fn eval(&self, node: Node<'a>, allow_write: bool) -> Result<Option<Frame>> {
        match node.kind() {
            "identifier" => {
                let name = self.source.name(node)?;
                self.tables
                    .get(name)
                    .cloned()
                    .map(Some)
                    .ok_or_else(|| error(node, format!("unknown table: {name}")))
            }
            "parenthesized_expression" => self.eval(field(node, "body")?, allow_write),
            "binary_operator" => {
                let op = field(node, "operator")?;
                match self.source.text(op) {
                    "|>" => (),
                    "%>%"
                        if self.libraries.contains("dplyr")
                            || self.libraries.contains("magrittr") => {}
                    _ => return Err(error(op, "unsupported table operator")),
                }
                let input = self.table(field(node, "lhs")?)?;
                let rhs = field(node, "rhs")?;
                self.call(rhs, self.source.call(rhs)?, Some(input), allow_write)
            }
            "call" => self.call(node, self.source.call(node)?, None, allow_write),
            _ => Err(error(node, format!("unsupported table expression: {}", node.kind()))),
        }
    }

    fn call(
        &self,
        node: Node<'a>,
        call: Call<'a>,
        input: Option<Frame>,
        allow_write: bool,
    ) -> Result<Option<Frame>> {
        let package = call.package;
        let name = call.name;
        let args = call.args.as_slice();
        let readr =
            package == Some("readr") || (package.is_none() && self.libraries.contains("readr"));
        let dt = package == Some("data.table");
        if (readr && name == "read_csv") || (dt && name == "fread") {
            let (None, [path]) = (input, args) else {
                return Err(error(node, "CSV read expects one file path"));
            };
            return self.read_csv(*path).map(Some);
        }
        if (readr && name == "write_csv") || (dt && name == "fwrite") {
            if !allow_write {
                return Err(error(node, "CSV write must end a statement"));
            }
            let (table, args) = self.input(node, input, args)?;
            let [path] = args else {
                return Err(error(node, "CSV write expects one file path after the table"));
            };
            self.write_csv(table, *path, if readr { "NA" } else { "" })?;
            return Ok(None);
        }
        if self.dplyr_package(package)
            && matches!(
                name,
                "filter"
                    | "select"
                    | "rename"
                    | "group_by"
                    | "mutate"
                    | "summarise"
                    | "summarize"
                    | "arrange"
                    | "ungroup"
            )
        {
            let (frame, args) = self.input(node, input, args)?;
            return self.verb(node, name, frame, args).map(Some);
        }
        Err(error(
            node,
            format!("unsupported call: {}", self.source.text(field(node, "function")?)),
        ))
    }

    fn input<'b>(
        &self,
        node: Node<'a>,
        input: Option<Frame>,
        args: &'b [Arg<'a>],
    ) -> Result<(Frame, &'b [Arg<'a>])> {
        if let Some(table) = input {
            return Ok((table, args));
        }
        let (arg, rest) =
            args.split_first().ok_or_else(|| error(node, "missing table argument"))?;
        Ok((self.table(arg.positional()?)?, rest))
    }

    fn verb(&self, node: Node<'a>, name: &str, frame: Frame, args: &[Arg<'a>]) -> Result<Frame> {
        let dplyr = self.libraries.contains("dplyr");
        let expr = |arg: &Arg<'a>| self.source.expr(arg.positional()?, dplyr);
        let group = |arg: &Arg<'a>| self.column_name(arg.positional()?);
        Ok(match name {
            "filter" => {
                let mut terms = args.iter().map(expr);
                let first =
                    terms.next().ok_or_else(|| error(node, "filter expects a condition"))??;
                frame.filter(terms.try_fold(first, |lhs, rhs| Ok::<_, String>(lhs & rhs?))?)
            }
            "select" => frame.select(
                args.iter()
                    .map(|arg| self.source.name(arg.positional()?))
                    .collect::<Result<Vec<_>>>()?,
            ),
            "rename" => {
                let names = args
                    .iter()
                    .map(|arg| Ok((self.output_name(*arg)?, self.column_name(arg.value)?)))
                    .collect::<Result<Vec<_>>>()?;
                frame.rename(names)
            }
            "group_by" => frame.group_by(args.iter().map(group).collect::<Result<Vec<_>>>()?),
            "mutate" | "summarise" | "summarize" => {
                let columns = args
                    .iter()
                    .map(|arg| Ok((self.output_name(*arg)?, self.source.expr(arg.value, dplyr)?)))
                    .collect::<Result<Vec<(&str, RExpr)>>>()?;
                if name == "mutate" {
                    frame.mutate(columns)
                } else {
                    frame.summarise(columns)
                }
            }
            "arrange" if args.is_empty() => frame,
            "arrange" => frame.arrange(
                args.iter().map(|arg| self.sort(arg.positional()?)).collect::<Result<Vec<_>>>()?,
            ),
            "ungroup" if args.is_empty() => frame.ungroup(),
            _ => return Err(error(node, format!("unsupported arguments to {name}"))),
        })
    }

    fn column_name(&self, node: Node<'a>) -> Result<&'a str> {
        if node.kind() != "identifier" {
            return Err(error(node, "expected a bare column name"));
        }
        self.source.name(node)
    }

    fn output_name(&self, arg: Arg<'a>) -> Result<&'a str> {
        let name = arg.name.ok_or_else(|| error(arg.value, "expected a named column"))?;
        if matches!(name, ".by" | ".groups" | ".keep" | ".before" | ".after") {
            return Err(error(arg.value, format!("unsupported named argument {name}")));
        }
        Ok(name)
    }

    fn sort(&self, node: Node<'a>) -> Result<Sort> {
        if node.kind() == "call" {
            let call = self.source.call(node)?;
            if call.name == "desc" && self.dplyr_package(call.package) {
                let [arg] = call.args.as_slice() else {
                    return Err(error(node, "desc expects one column"));
                };
                return Ok(desc(self.column_name(arg.positional()?)?));
            }
        }
        Ok(asc(self.column_name(node)?))
    }

    fn dplyr_package(&self, package: Option<&str>) -> bool {
        package == Some("dplyr") || (package.is_none() && self.libraries.contains("dplyr"))
    }

    fn path(&self, arg: Arg<'a>) -> Result<&'a str> {
        let node = arg.positional()?;
        if node.kind() != "string" {
            return Err(error(node, "expected a quoted CSV path"));
        }
        let path = self.source.name(node)?;
        if path.contains("://") {
            return Err(error(node, "only local CSV files are supported"));
        }
        Ok(path)
    }

    fn read_csv(&self, arg: Arg<'a>) -> Result<Frame> {
        let path = self.path(arg)?;
        let options =
            CsvReadOptions::default().with_infer_schema_length(None).map_parse_options(|p| {
                p.with_null_values(Some(NullValues::AllColumns(vec!["NA".into()])))
            });
        read_csv_with(path, options).map_err(|err| error(arg.value, format!("{path}: {err}")))
    }

    fn write_csv(&self, table: Frame, arg: Arg<'a>, null: &str) -> Result<()> {
        let path = self.path(arg)?;
        write_csv_with(table, path, null).map_err(|err| error(arg.value, format!("{path}: {err}")))
    }
}
