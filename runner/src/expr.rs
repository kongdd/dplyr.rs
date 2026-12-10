use crate::syntax::{error, field, Result, Source};
use dplyr::{col, first, is_na, last, lit, max, mean, min, n, sum, RExpr};
use tree_sitter::Node;

impl<'a> Source<'a> {
    pub fn expr(self, node: Node<'a>, dplyr_loaded: bool) -> Result<RExpr> {
        let text = self.text(node);
        let invalid_number = || error(node, "unsupported numeric literal");
        Ok(match node.kind() {
            "identifier" => col(self.name(node)?),
            "string" => lit(self.name(node)?.to_owned()),
            "float" => lit(text.parse::<f64>().map_err(|_| invalid_number())?),
            "integer" => {
                lit(text.trim_end_matches('L').parse::<i32>().map_err(|_| invalid_number())?)
            }
            "true" => lit(true),
            "false" => lit(false),
            "parenthesized_expression" => self.expr(field(node, "body")?, dplyr_loaded)?,
            "unary_operator" => {
                let op = field(node, "operator")?;
                let rhs = self.expr(field(node, "rhs")?, dplyr_loaded)?;
                match self.text(op) {
                    "!" => !rhs,
                    "-" => -rhs,
                    _ => return Err(error(op, "unsupported unary operator")),
                }
            }
            "binary_operator" => {
                let op = field(node, "operator")?;
                let lhs = self.expr(field(node, "lhs")?, dplyr_loaded)?;
                let rhs = self.expr(field(node, "rhs")?, dplyr_loaded)?;
                match self.text(op) {
                    "+" => lhs + rhs,
                    "-" => lhs - rhs,
                    "*" => lhs * rhs,
                    "/" => lhs / rhs,
                    "==" => lhs.eq(rhs),
                    "!=" => lhs.ne(rhs),
                    "<" => lhs.lt(rhs),
                    "<=" => lhs.le(rhs),
                    ">" => lhs.gt(rhs),
                    ">=" => lhs.ge(rhs),
                    "&" => lhs & rhs,
                    "|" => lhs | rhs,
                    _ => return Err(error(op, "unsupported column operator")),
                }
            }
            "call" => self.expr_call(node, dplyr_loaded)?,
            _ => {
                return Err(error(node, format!("unsupported column expression: {}", node.kind())))
            }
        })
    }

    fn expr_call(self, node: Node<'a>, dplyr_loaded: bool) -> Result<RExpr> {
        let call = self.call(node)?;
        let args = call.args.as_slice();
        let base = matches!(call.package, None | Some("base"));
        let dplyr = call.package == Some("dplyr") || (call.package.is_none() && dplyr_loaded);
        let one = |arg: crate::syntax::Arg<'a>| self.expr(arg.positional()?, dplyr_loaded);
        match (call.name, args) {
            ("n", []) if dplyr => Ok(n()),
            ("first", [arg]) if dplyr => Ok(first(one(*arg)?)),
            ("last", [arg]) if dplyr => Ok(last(one(*arg)?)),
            ("is.na", [arg]) if base => Ok(is_na(one(*arg)?)),
            ("mean" | "sum" | "min" | "max", [arg, rest @ ..]) if base => {
                let value = one(*arg)?;
                let na_rm = match rest {
                    [] => false,
                    [arg] if arg.name == Some("na.rm") => match arg.value.kind() {
                        "true" => true,
                        "false" => false,
                        _ => return Err(error(arg.value, "na.rm must be TRUE or FALSE")),
                    },
                    _ => return Err(error(node, "expected one column and optional na.rm")),
                };
                let fun = match call.name {
                    "mean" => mean,
                    "sum" => sum,
                    "min" => min,
                    _ => max,
                };
                Ok(fun(value, na_rm))
            }
            _ => Err(error(node, format!("unsupported column call: {}", call.name))),
        }
    }
}
