use proc_macro2::TokenStream as Tokens;
use quote::quote;
use std::collections::BTreeMap;
use syn::{
    ext::IdentExt, parenthesized, parse::ParseStream, token, Ident, Lit, LitFloat, Result, Token,
};

pub(crate) struct Context<'a> {
    pub root: &'a Tokens,
    pub across_column: Option<&'a Ident>,
}

impl Context<'_> {
    // R 的 ! 弱于比较，&/| 也弱于比较；不能交给 syn::Expr 的 Rust 优先级。
    pub fn expr(&self, input: ParseStream, minimum: u8) -> Result<Tokens> {
        let root = self.root;
        let mut left = if input.peek(Token![!]) && !input.peek(Token![!=]) {
            input.parse::<Token![!]>()?;
            let rhs = self.expr(input, 30)?;
            quote!(!(#rhs))
        } else if input.peek(Token![-]) || input.peek(Token![+]) {
            let negative = input.peek(Token![-]);
            input.parse::<proc_macro2::TokenTree>()?;
            let rhs = self.expr(input, 70)?;
            // 真正的取负保留浮点负零；unary + 也需要数值类型校验。
            if negative {
                quote!(-(#rhs))
            } else {
                quote!(#root::lit(1i32) * (#rhs))
            }
        } else {
            self.atom(input)?
        };
        let mut compared = false;
        while let Some((symbol, power, count)) = operator(input)? {
            if power < minimum {
                break;
            }
            if power == 40 && compared {
                return Err(
                    input.error("chained comparisons are unsupported; join comparisons with &")
                );
            }
            let mut op = Tokens::new();
            for _ in 0..count {
                op.extend([input.parse::<proc_macro2::TokenTree>()?]);
            }
            let right = self.expr(input, power + 1)?;
            left = if power == 40 {
                compared = true;
                let method = Ident::new(
                    match symbol {
                        "==" => "eq",
                        "!=" => "ne",
                        ">" => "gt",
                        ">=" => "ge",
                        "<" => "lt",
                        _ => "le",
                    },
                    input.span(),
                );
                quote!((#left).#method(#right))
            } else {
                quote!((#left) #op (#right))
            };
        }
        Ok(left)
    }

    fn atom(&self, input: ParseStream) -> Result<Tokens> {
        let root = self.root;
        if input.peek(token::Paren) {
            let inner;
            parenthesized!(inner in input);
            let value = self.expr(&inner, 0)?;
            super::end(&inner)?;
            return Ok(value);
        }
        if input.peek(Token![.]) {
            input.parse::<Token![.]>()?;
            let x: Ident = input.parse()?;
            if let Some(column) = self.across_column.filter(|_| x == "x") {
                return Ok(quote!(#root::col(#column)));
            }
            return Err(syn::Error::new(x.span(), "expected .x in an across formula"));
        }
        if input.peek(Token![@]) {
            let value = external(input)?;
            return Ok(quote!(#root::lit(#value)));
        }
        if input.peek(Lit) {
            let value: Lit = input.parse()?;
            let value = match value {
                // R 中 2 是 double；显式 2i32/2i64 仍保持 Rust 的整数类型。
                Lit::Int(ref n) if n.suffix().is_empty() => {
                    let n = LitFloat::new(&format!("{}.0", n.base10_digits()), n.span());
                    quote!(#n)
                }
                Lit::Int(_) | Lit::Float(_) | Lit::Str(_) | Lit::Bool(_) => quote!(#value),
                _ => {
                    return Err(syn::Error::new_spanned(
                        value,
                        "expected numeric, string, or logical literal",
                    ))
                }
            };
            return Ok(quote!(#root::lit(#value)));
        }
        let ident = input.call(Ident::parse_any)?;
        if input.peek(token::Paren) {
            let inner;
            parenthesized!(inner in input);
            return self.call(ident, &inner);
        }
        let text = ident.to_string();
        let text = text.strip_prefix("r#").unwrap_or(&text);
        Ok(match text {
            "TRUE" => quote!(#root::lit(true)),
            "FALSE" => quote!(#root::lit(false)),
            "NaN" => quote!(#root::lit(::std::f64::NAN)),
            "Inf" => quote!(#root::lit(::std::f64::INFINITY)),
            "NA" | "NA_real_" | "NA_integer_" | "NA_character_" | "NA_complex_" | "NULL" => {
                return Err(syn::Error::new(ident.span(), "R missing-value constants are not supported; use None in input data, or col(\"NA\") for a column named NA"));
            }
            _ => quote!(#root::col(#text)),
        })
    }

    fn call(&self, function: Ident, input: ParseStream) -> Result<Tokens> {
        let root = self.root;
        let name = function.to_string();
        if name == "n" {
            super::end(input)?;
            return Ok(quote!(#root::n()));
        }
        if name == "n_distinct" {
            return self.n_distinct(input);
        }
        if name == "col" {
            let name: syn::LitStr = input.parse()?;
            super::comma(input)?;
            super::end(input)?;
            return Ok(quote!(#root::col(#name)));
        }
        if name == "sprintf" {
            let pattern = scalar(input)?;
            input.parse::<Token![,]>()?;
            let x = self.expr(input, 0)?;
            super::comma(input)?;
            super::end(input)?;
            return Ok(quote!(#root::sprintf(#pattern, #x)));
        }
        if matches!(name.as_str(), "gap_id" | "pmin" | "pmax" | "offset" | "format") {
            let x = self.expr(input, 0)?;
            input.parse::<Token![,]>()?;
            let y = if matches!(name.as_str(), "offset" | "format") {
                scalar(input)?
            } else {
                self.expr(input, 0)?
            };
            super::comma(input)?;
            super::end(input)?;
            return Ok(quote!(#root::#function(#x, #y)));
        }
        let allowed: &[&str] = match name.as_str() {
            "sum" | "mean" | "min" | "max" => &["na_rm"],
            "lag" => &["n", "default"],
            "lead" => &["n"],
            "diff" => &["lag"],
            "paste" => &["collapse"],
            "is_na" | "is_nan" | "cumsum" | "first" | "last" | "as_datetime" => &[],
            _ => return Err(syn::Error::new(function.span(), "unsupported R expression function")),
        };
        let value = self.expr(input, 0)?;
        let mut options = BTreeMap::new();
        while !input.is_empty() {
            input.parse::<Token![,]>()?;
            if input.is_empty() {
                break;
            }
            let key = if input.peek(Ident) && input.peek2(Token![=]) {
                let key: Ident = input.parse()?;
                input.parse::<Token![=]>()?;
                key.to_string()
            } else if matches!(name.as_str(), "lag" | "lead" | "diff") && options.is_empty() {
                allowed[0].to_owned()
            } else {
                return Err(input.error("expected a named function argument"));
            };
            if !allowed.contains(&key.as_str()) || options.contains_key(&key) {
                return Err(input.error("unknown or repeated function argument"));
            }
            let option = if key == "default" { self.expr(input, 0)? } else { scalar(input)? };
            options.insert(key, option);
        }
        Ok(match name.as_str() {
            "sum" | "mean" | "min" | "max" => {
                let remove = options.remove("na_rm").unwrap_or_else(|| quote!(false));
                quote!(#root::#function(#value, #remove))
            }
            "lag" | "lead" | "diff" => {
                let key = if name == "diff" { "lag" } else { "n" };
                let n = options.remove(key).unwrap_or_else(|| quote!(1i64));
                if let Some(default) = options.remove("default") {
                    quote!(#root::lag_default(#value, #n, #default))
                } else {
                    quote!(#root::#function(#value, #n))
                }
            }
            "paste" => {
                let collapse = options
                    .remove("collapse")
                    .ok_or_else(|| input.error("paste requires collapse=\"separator\""))?;
                quote!(#root::paste(#value, #collapse))
            }
            _ => quote!(#root::#function(#value)),
        })
    }

    fn n_distinct(&self, input: ParseStream) -> Result<Tokens> {
        let mut values = Vec::new();
        let mut na_rm = None;
        while !input.is_empty() {
            if input.peek(Ident) && input.peek2(Token![=]) && !input.peek2(Token![==]) {
                let option: Ident = input.parse()?;
                if option != "na_rm" || na_rm.is_some() {
                    return Err(syn::Error::new(
                        option.span(),
                        "unknown or repeated n_distinct option",
                    ));
                }
                input.parse::<Token![=]>()?;
                na_rm = Some(scalar(input)?);
            } else {
                values.push(self.expr(input, 0)?);
            }
            super::comma(input)?;
        }
        if values.is_empty() {
            return Err(input.error("n_distinct requires at least one expression"));
        }
        let root = self.root;
        let na_rm = na_rm.unwrap_or_else(|| quote!(false));
        Ok(quote!(#root::n_distinct([#(#values),*], #na_rm)))
    }
}

fn external(input: ParseStream) -> Result<Tokens> {
    input.parse::<Token![@]>()?;
    if input.peek(token::Paren) {
        let inner;
        parenthesized!(inner in input);
        let value: syn::Expr = inner.parse()?;
        super::end(&inner)?;
        Ok(quote!(#value))
    } else {
        let value = input.call(Ident::parse_any)?;
        Ok(quote!(#value))
    }
}

pub(super) fn scalar(input: ParseStream) -> Result<Tokens> {
    let value = if input.peek(Token![@]) {
        external(input)?
    } else {
        let sign = if input.peek(Token![-]) || input.peek(Token![+]) {
            Some(input.parse::<proc_macro2::TokenTree>()?)
        } else {
            None
        };
        if input.peek(Lit) {
            let value: Lit = input.parse()?;
            if sign.is_some() && !matches!(value, Lit::Int(_) | Lit::Float(_)) {
                return Err(syn::Error::new_spanned(value, "a sign requires a numeric literal"));
            }
            if !matches!(value, Lit::Int(_) | Lit::Float(_) | Lit::Str(_) | Lit::Bool(_)) {
                return Err(syn::Error::new_spanned(value, "unsupported scalar literal"));
            }
            // Rust 不支持前缀 +；标量参数中的 +literal 直接消去。
            if sign.as_ref().is_some_and(|s| s.to_string() == "-") {
                quote!(-#value)
            } else {
                quote!(#value)
            }
        } else if sign.is_none() && input.peek(Ident) {
            let ident: Ident = input.parse()?;
            match ident.to_string().as_str() {
                "TRUE" => quote!(true),
                "FALSE" => quote!(false),
                _ => {
                    return Err(syn::Error::new(
                        ident.span(),
                        "external scalar values require @name or @(Rust expression)",
                    ))
                }
            }
        } else {
            return Err(input.error("expected a scalar literal or @external value"));
        }
    };
    if !input.is_empty() && !input.peek(Token![,]) {
        return Err(input.error("put a Rust scalar expression inside @(...)"));
    }
    Ok(value)
}

fn operator(input: ParseStream) -> Result<Option<(&'static str, u8, usize)>> {
    if input.peek(Token![&&]) || input.peek(Token![||]) {
        return Err(input.error(
            "use vector operators & and |; R scalar short-circuit operators are unsupported",
        ));
    }
    macro_rules! ops {
        ($($token:tt => ($name:literal, $power:literal, $count:literal)),* $(,)?) => {
            $(if input.peek(Token![$token]) { return Ok(Some(($name, $power, $count))); })*
        };
    }
    ops!(== => ("==", 40, 2), != => ("!=", 40, 2), >= => (">=", 40, 2), <= => ("<=", 40, 2),
        > => (">", 40, 1), < => ("<", 40, 1), | => ("|", 10, 1), & => ("&", 20, 1),
        + => ("+", 50, 1), - => ("-", 50, 1), * => ("*", 60, 1), / => ("/", 60, 1));
    Ok(None)
}

#[cfg(test)]
mod tests {
    use super::*;
    use syn::parse::Parser;

    fn parse(input: &str) -> Result<String> {
        let root = quote!(crate);
        let parser = |input: ParseStream| {
            let result = Context { root: &root, across_column: None }.expr(input, 0)?;
            crate::end(input)?;
            Ok(result.to_string())
        };
        parser.parse_str(input)
    }

    #[test]
    fn uses_r_precedence() {
        let comparison = parse("Q > 2 & P > 0").unwrap();
        assert_eq!(comparison, parse("(Q > 2) & (P > 0)").unwrap());
        assert_eq!(parse("!Q > 2").unwrap(), parse("!(Q > 2)").unwrap());
        assert_eq!(parse("Q + P * 2").unwrap(), parse("Q + (P * 2)").unwrap());
    }

    #[test]
    fn rejects_unsupported_or_ambiguous_syntax() {
        for bad in [
            "Q > 2 > 0",
            "Q && P",
            "Q || P",
            "sqrt(Q)",
            "Q.foo()",
            "max(Q, na_rm=true, na_rm=false)",
            "n_distinct()",
            "n_distinct(na_rm=true)",
            "n_distinct(Q, unknown=1)",
            "n_distinct(Q, na_rm=true, na_rm=false)",
            "lag(Q, unknown=1)",
            "max(Q, na_rm=flag)",
            "lag(Q, n=offset)",
            "paste(Q, collapse=separator)",
            "lag(Q, n=2+1)",
            "NA",
            "NA_real_",
            "NA_integer_",
            "NA_character_",
            "NA_complex_",
            "NULL",
        ] {
            assert!(parse(bad).is_err(), "accepted {bad}");
        }
    }

    #[test]
    fn scalar_options_require_explicit_external_values() {
        for valid in [
            "max(Q, na_rm=@flag)",
            "max(Q, na_rm=TRUE)",
            "n_distinct(Q == P, na_rm=@flag, P * 2,)",
            "lag(Q, n=@(cfg.n + 1))",
            "lag(Q, -1)",
            "lag(Q, +1)",
            "paste(Q, collapse=\":\")",
        ] {
            assert!(parse(valid).is_ok(), "rejected {valid}");
        }
    }
}
