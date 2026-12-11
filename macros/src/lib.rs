//! 仅翻译已支持的 R 数据操作；运行时语义仍由 Frame/RExpr 统一处理。
mod expr;

use proc_macro::TokenStream;
use proc_macro2::{TokenStream as Tokens, TokenTree};
use quote::quote;
use syn::{
    ext::IdentExt,
    parenthesized,
    parse::{discouraged::Speculative, ParseStream, Parser},
    token, Expr, Ident, LitStr, Result, Stmt, Token,
};

#[proc_macro]
pub fn r_impl(input: TokenStream) -> TokenStream {
    expand(input, false)
}

#[proc_macro]
pub fn dt_impl(input: TokenStream) -> TokenStream {
    expand(input, true)
}

fn expand(input: TokenStream, dt: bool) -> TokenStream {
    let parser = |input: ParseStream| {
        // 包装宏传入的 $crate 原样保留，支持依赖重命名与库内调用。
        let mut root = Tokens::new();
        while !input.is_empty() && !input.peek(Token![;]) {
            root.extend([input.parse::<TokenTree>()?]);
        }
        input.parse::<Token![;]>()?;
        if root.is_empty() {
            return Err(input.error("missing macro crate prefix"));
        }
        let cx = expr::Context { root: &root, across_column: None };
        if dt {
            return table(input, &cx);
        }
        if input.peek(Token![let]) {
            let body = statements(input, &cx)?;
            return Ok(quote!(::core::result::Result::Ok({ #body })));
        }
        if is_assignment(input) {
            statements(input, &cx)
        } else {
            pipeline(input, &cx)
        }
    };
    parser.parse(input).unwrap_or_else(syn::Error::into_compile_error).into()
}

fn is_assignment(input: ParseStream) -> bool {
    input.peek(Ident) && input.peek2(Token![<]) && input.peek3(Token![-])
}

fn statements(input: ParseStream, cx: &expr::Context) -> Result<Tokens> {
    let mut output = Tokens::new();
    while !input.is_empty() {
        if !is_assignment(input) {
            let ahead = input.fork();
            let stmt = match ahead.parse::<Stmt>() {
                Ok(stmt) => stmt,
                Err(err) => {
                    let tail: Expr = input.parse().map_err(|_| err)?;
                    return Ok(quote!(#output #tail));
                }
            };
            input.advance_to(&ahead);
            output.extend(quote!(#stmt));
            continue;
        }
        let name: Ident = input.parse()?;
        input.parse::<Token![<]>()?;
        input.parse::<Token![-]>()?;
        let mut rhs = Tokens::new();
        while !input.is_empty() && !input.peek(Token![;]) {
            rhs.extend([input.parse::<TokenTree>()?]);
        }
        let result = (|rhs: ParseStream| pipeline(rhs, cx)).parse2(rhs)?;
        output.extend(quote!(let #name = (#result)?;));
        if !input.is_empty() {
            input.parse::<Token![;]>()?;
        }
    }
    Ok(output)
}

fn source(input: ParseStream, dt: bool, root: &Tokens) -> Result<Tokens> {
    let mut value = Tokens::new();
    while !input.is_empty()
        && !(dt && input.peek(Token![,]))
        && !(input.peek(Token![|]) && input.peek2(Token![>]))
    {
        value.extend([input.parse::<TokenTree>()?]);
    }
    syn::parse2::<Expr>(value.clone())?;
    Ok(quote!(#root::Frame::from(&(#value))))
}

fn end(input: ParseStream) -> Result<()> {
    if input.is_empty() {
        Ok(())
    } else {
        Err(input.error("unexpected tokens in R-style syntax"))
    }
}

fn comma(input: ParseStream) -> Result<()> {
    if !input.is_empty() {
        input.parse::<Token![,]>()?;
    }
    Ok(())
}

fn name(input: ParseStream) -> Result<LitStr> {
    if input.peek(LitStr) {
        return input.parse();
    }
    let ident = input.call(Ident::parse_any)?;
    let text = ident.to_string();
    Ok(LitStr::new(text.strip_prefix("r#").unwrap_or(&text), ident.span()))
}

fn names(input: ParseStream) -> Result<Tokens> {
    let mut values = Vec::new();
    while !input.is_empty() {
        values.push(name(input)?);
        comma(input)?;
    }
    Ok(if values.is_empty() {
        quote!(::std::iter::empty::<&str>())
    } else {
        quote!([#(#values),*])
    })
}

fn columns(input: ParseStream, cx: &expr::Context) -> Result<Tokens> {
    let mut values = Vec::new();
    while !input.is_empty() {
        let name = name(input)?;
        input.parse::<Token![=]>()?;
        let value = cx.expr(input, 0)?;
        values.push(quote!((#name, #value)));
        comma(input)?;
    }
    Ok(quote!([#(#values),*]))
}

fn distinct_args(input: ParseStream) -> Result<Tokens> {
    let mut keys = Vec::new();
    let mut keep_all = None;
    while !input.is_empty() {
        let dotted = input.peek(Token![.]);
        if dotted {
            input.parse::<Token![.]>()?;
        }
        let key = name(input)?;
        if dotted || input.peek(Token![=]) {
            if key.value() != "keep_all" || keep_all.is_some() {
                return Err(syn::Error::new(key.span(), "unknown or repeated distinct option"));
            }
            input.parse::<Token![=]>()?;
            keep_all = Some(expr::scalar(input)?);
        } else {
            keys.push(key);
        }
        comma(input)?;
    }
    let keep_all = keep_all.unwrap_or_else(|| quote!(false));
    Ok(quote!(&[#(#keys),*], #keep_all))
}

fn count_args(input: ParseStream, cx: &expr::Context) -> Result<Tokens> {
    let mut keys = Vec::new();
    let (mut wt, mut sort, mut output, mut drop) = (None, None, None, None);
    let option = quote!(::core::option::Option);
    while !input.is_empty() {
        let dotted = input.peek(Token![.]);
        if dotted {
            input.parse::<Token![.]>()?;
        }
        let key = name(input)?;
        if !dotted && !input.peek(Token![=]) {
            keys.push(quote!((#key, #option::None)));
        } else {
            input.parse::<Token![=]>()?;
            let slot = match (dotted, key.value().as_str()) {
                (false, "wt") => &mut wt,
                (false, "sort") => &mut sort,
                (false, "name") => &mut output,
                (true, "drop") => &mut drop,
                (true, _) => return Err(syn::Error::new(key.span(), "unknown count option")),
                _ => {
                    let value = cx.expr(input, 0)?;
                    keys.push(quote!((#key, #option::Some(#value))));
                    comma(input)?;
                    continue;
                }
            };
            if slot.is_some() {
                return Err(syn::Error::new(key.span(), "repeated count option"));
            }
            let nullable = matches!(key.value().as_str(), "wt" | "name");
            let ahead = input.fork();
            let null = nullable
                && ahead.parse::<Ident>().is_ok_and(|id| id == "NULL")
                && (ahead.is_empty() || ahead.peek(Token![,]));
            let value = if null {
                input.parse::<Ident>()?;
                quote!(#option::None)
            } else {
                let value =
                    if key.value() == "wt" { cx.expr(input, 0)? } else { expr::scalar(input)? };
                if nullable {
                    quote!(#option::Some(#value))
                } else {
                    value
                }
            };
            *slot = Some(value);
        }
        comma(input)?;
    }
    let root = cx.root;
    let wt = wt.unwrap_or_else(|| quote!(#option::None));
    let sort = sort.unwrap_or_else(|| quote!(false));
    let output = output.unwrap_or_else(|| quote!(#option::None));
    let drop = drop.unwrap_or_else(|| quote!(true));
    Ok(
        quote!([#(#keys),*], #root::CountOptions { wt: #wt, sort: #sort, name: #output, drop: #drop }),
    )
}

fn slice_extrema_args(input: ParseStream) -> Result<Tokens> {
    let (mut order_by, mut n, mut with_ties, mut na_rm) = (None, None, None, None);
    while !input.is_empty() {
        let key = name(input)?;
        let (slot, value) = if input.peek(Token![=]) {
            input.parse::<Token![=]>()?;
            match key.value().as_str() {
                "order_by" => {
                    let column = name(input)?;
                    (&mut order_by, quote!(#column))
                }
                "n" => (&mut n, expr::scalar(input)?),
                "with_ties" => (&mut with_ties, expr::scalar(input)?),
                "na_rm" => (&mut na_rm, expr::scalar(input)?),
                _ => return Err(syn::Error::new(key.span(), "unknown slice option")),
            }
        } else {
            (&mut order_by, quote!(#key))
        };
        if slot.replace(value).is_some() {
            return Err(syn::Error::new(key.span(), "repeated slice argument"));
        }
        comma(input)?;
    }
    let order_by = order_by.ok_or_else(|| input.error("slice requires an order_by column"))?;
    let n = n.unwrap_or_else(|| quote!(1));
    let with_ties = with_ties.unwrap_or_else(|| quote!(true));
    let na_rm = na_rm.unwrap_or_else(|| quote!(false));
    Ok(quote!(#order_by, #n, #with_ties, #na_rm))
}

/// across 作为单个动词参数：选列后复用现有的批量赋值或分组汇总。
fn across(input: ParseStream, root: &Tokens, frame: &Tokens, verb: &Ident) -> Result<Tokens> {
    let selector = name(input)?;
    let selection = if input.peek(token::Paren) {
        let args;
        parenthesized!(args in input);
        let selection = match selector.value().as_str() {
            "c" => {
                let mut cols = Vec::new();
                while !args.is_empty() {
                    cols.push(name(&args)?);
                    comma(&args)?;
                }
                quote!(#root::Across::Names(&[#(#cols),*]))
            }
            "everything" => quote!(#root::Across::Everything),
            "where" if args.parse::<Ident>()? == "is_numeric" => quote!(#root::Across::Numeric),
            _ => return Err(syn::Error::new(selector.span(), "unsupported across selector")),
        };
        end(&args)?;
        selection
    } else {
        quote!(#root::Across::Names(&[#selector]))
    };
    input.parse::<Token![,]>()?;
    let column = Ident::new("__across_col", proc_macro2::Span::mixed_site());
    let cx = expr::Context { root, across_column: Some(&column) };
    let value = if input.peek(Token![~]) {
        input.parse::<Token![~]>()?;
        cx.expr(input, 0)?
    } else {
        let f: Ident = input.parse()?;
        (|args: ParseStream| cx.expr(args, 0)).parse2(quote!(#f(.x)))?
    };
    comma(input)?;
    end(input)?;
    let method = if verb == "mutate" { quote!(assign) } else { quote!(summarise) };
    let target = Ident::new("frame", column.span());
    let columns = Ident::new("columns", column.span());
    Ok(quote!(#frame.with_across(#selection, |#target, #columns| {
        #target.#method(#columns.iter().map(|#column| (#column.as_str(), #value)))
    })))
}

fn pipeline(input: ParseStream, cx: &expr::Context) -> Result<Tokens> {
    let mut result = source(input, false, cx.root)?;
    while !input.is_empty() {
        input.parse::<Token![|]>()?;
        input.parse::<Token![>]>()?;
        let verb: Ident = input.parse()?;
        let args;
        parenthesized!(args in input);
        let text = verb.to_string();
        if matches!(text.as_str(), "mutate" | "summarise")
            && args.peek2(token::Paren)
            && args.fork().parse::<Ident>().is_ok_and(|id| id == "across")
        {
            args.parse::<Ident>()?;
            let inner;
            parenthesized!(inner in args);
            result = across(&inner, cx.root, &result, &verb)?;
            comma(&args)?;
            end(&args)?;
            continue;
        }
        if text == "count" {
            let args = count_args(&args, cx)?;
            result = quote!(#result.count_by(#args));
            continue;
        }
        let values = match text.as_str() {
            "select" | "select_any" | "drop" | "group_by" | "by" | "keyby" => names(&args)?,
            "mutate" | "assign" | "summarise" | "j" => columns(&args, cx)?,
            "distinct" => distinct_args(&args)?,
            "filter" => {
                let mut value = cx.expr(&args, 0)?;
                while !args.is_empty() {
                    comma(&args)?;
                    if args.is_empty() {
                        break;
                    }
                    let rhs = cx.expr(&args, 0)?;
                    value = quote!((#value) & (#rhs));
                }
                value
            }
            "rename" => {
                let mut pairs = Vec::new();
                while !args.is_empty() {
                    let new = name(&args)?;
                    args.parse::<Token![=]>()?;
                    let old = name(&args)?;
                    pairs.push(quote!((#new, #old)));
                    comma(&args)?;
                }
                quote!([#(#pairs),*])
            }
            "slice_min" | "slice_max" => slice_extrema_args(&args)?,
            "arrange" => {
                let mut values = Vec::new();
                let root = cx.root;
                while !args.is_empty() {
                    let (direction, column) = if args.peek(Ident) && args.peek2(token::Paren) {
                        let direction: Ident = args.parse()?;
                        if direction != "asc" && direction != "desc" {
                            return Err(syn::Error::new(
                                direction.span(),
                                "arrange supports columns, asc(column), or desc(column)",
                            ));
                        }
                        let inner;
                        parenthesized!(inner in args);
                        let column = name(&inner)?;
                        end(&inner)?;
                        (direction, column)
                    } else {
                        (Ident::new("asc", args.span()), name(&args)?)
                    };
                    values.push(quote!(#root::#direction(#column)));
                    comma(&args)?;
                }
                quote!([#(#values),*])
            }
            "pipe" => {
                let f: Expr = args.parse()?;
                quote!(#f)
            }
            "ungroup" | "collect" => {
                end(&args)?;
                if text == "collect" && !input.is_empty() {
                    return Err(input.error("collect() must be the final pipeline stage"));
                }
                Tokens::new()
            }
            _ => {
                // 与 R 的 |> 一致：x |> f(a) 展开为 f(x, a)。
                let extra = args.parse_terminated(|p| p.parse::<Expr>(), Token![,])?;
                result = quote!(#verb(#result, #extra));
                continue;
            }
        };
        end(&args)?;
        result = quote!(#result.#verb(#values));
    }
    Ok(result)
}

fn table(input: ParseStream, cx: &expr::Context) -> Result<Tokens> {
    let source = source(input, true, cx.root)?;
    input.parse::<Token![,]>()?;
    let root = cx.root;
    let predicate = if input.peek(token::Bracket) || input.peek(Token![,]) {
        if input.peek(Token![,]) {
            input.parse::<Token![,]>()?;
        }
        quote!(#root::lit(true))
    } else {
        let predicate = cx.expr(input, 0)?;
        input.parse::<Token![,]>()?;
        predicate
    };
    let inner;
    syn::bracketed!(inner in input);
    let columns = columns(&inner, cx)?;
    let mut result = quote!(#source.ungroup().filter(#predicate));
    if !input.is_empty() {
        input.parse::<Token![,]>()?;
    }
    if input.is_empty() {
        return Ok(quote!(#result.j(#columns)));
    }
    let grouping: Ident = input.parse()?;
    if grouping != "by" && grouping != "keyby" {
        return Err(syn::Error::new(grouping.span(), "expected by=column or keyby=(columns)"));
    }
    input.parse::<Token![=]>()?;
    let keys = if input.peek(token::Paren) {
        let inner;
        parenthesized!(inner in input);
        names(&inner)?
    } else {
        let name = name(input)?;
        quote!([#name])
    };
    comma(input)?;
    end(input)?;
    result = quote!(#result.#grouping(#keys).summarise(#columns));
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates_distinct_options() {
        for valid in ["", "keep_all, a,", "a, .keep_all=TRUE", "keep_all=@flag, a"] {
            assert!(distinct_args.parse_str(valid).is_ok(), "rejected {valid}");
        }
        for bad in ["a, keep_all=true, .keep_all=false", "a, .unknown=true", "a, .keep_all"] {
            assert!(distinct_args.parse_str(bad).is_err(), "accepted {bad}");
        }
    }

    #[test]
    fn count_rejects_repeated_and_unknown_options() {
        let cx = expr::Context { root: &quote!(dplyr), across_column: None };
        let parse = |input: ParseStream| count_args(input, &cx);
        assert!(parse.parse_str("g, .drop = TRUE, .drop = FALSE").is_err());
        assert!(parse.parse_str("g, .unknown = FALSE").is_err());
        assert!(parse.parse_str("g, sort = flag").is_err());
    }

    #[test]
    fn slice_requires_one_order_column_and_known_unique_options() {
        let parse = |input: ParseStream| slice_extrema_args(input);
        for args in ["", "n = 2", "x, y", "x, order_by = y", "x, n = 2, n = 1", "x, prop = 0.5"] {
            assert!(parse.parse_str(args).is_err(), "{args}");
        }
    }
}
