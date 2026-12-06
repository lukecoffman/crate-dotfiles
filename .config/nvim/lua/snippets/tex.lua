-- lua/snippets/tex.lua
-- It would be nice to set the next jump locations as a tree based on deliminters
local ls = require("luasnip")

local s  = ls.snippet
local t  = ls.text_node
local i  = ls.insert_node
local c  = ls.choice_node
local sn = ls.snippet_node
local f = ls.function_node

local fmt = require("luasnip.extras.fmt").fmt
local rep = require("luasnip.extras").rep
local postfix = require("luasnip.extras.postfix").postfix
local fmta = require("luasnip.extras.fmt").fmta

-- Use vimtex to detect math mode.
local function in_mathzone()
  local ok, res = pcall(vim.fn["vimtex#syntax#in_mathzone"])
  return ok and res == 1
end

local function math_context()
  return in_mathzone()
end

local function autosnip(trig, nodes)
  return s({
    trig = trig,
    snippetType = "autosnippet",
    condition = math_context,
    wordTrig = false,
  }, nodes)
end

local function postsnip(trig, command)
  return postfix({
    trig = trig,
    snippetType = "autosnippet",
    condition = math_context,
    wordTrig = false,

    -- Capture TeX-ish expressions before the postfix trigger.
    -- This handles things like:
    --   x:k:
    --   \psi:k:
    --   \lambda:k:
    --   x_1:k:
    match_pattern = "[\\%a%d_%^{}]+",
  }, {
    f(function(_, parent)
      return "\\" .. command .. "{" .. parent.snippet.env.POSTFIX_MATCH .. "}"
    end),
  })
end

ls.add_snippets("tex", {
  ---------------------------------------------------------------------------
  -- Normal LaTeX structure snippets
  ---------------------------------------------------------------------------

  -- beg -> \begin{env} ... \end{env}, env mirrored
  s("beg", fmt([[
  \begin{{{env}}}
  {body}
  \end{{{env_end}}}
  {finish}
  ]], {
    env = i(1, "environment"),
    body = i(2),
    env_end = rep(1),
    finish = i(0),
  })),

  -- Section
  s("sec", fmt([[
  \section{{{title}}}
  \label{{sec:{label}}}

  {body}
  ]], {
    title = i(1, "Section title"),
    label = i(2, "label"),
    body = i(0),
  })),

  -- Subsection
  s("ssec", fmt([[
  \subsection{{{title}}}
  \label{{subsec:{label}}}

  {body}
  ]], {
    title = i(1, "Subsection title"),
    label = i(2, "label"),
    body = i(0),
  })),

  -- Subsubsection
  s("sssec", fmt([[
  \subsubsection{{{title}}}
  \label{{subsubsec:{label}}}

  {body}
  ]], {
    title = i(1, "Subsubsection title"),
    label = i(2, "label"),
    body = i(0),
  })),

  -- Theorem
  s("thm", fmt([[
  \begin{{theorem}}
  {body}
  \end{{theorem}}
  {finish}
  ]], {
    body = i(1),
    finish = i(0),
  })),

  -- Lemma
  s("lem", fmt([[
  \begin{{lemma}}
  {body}
  \end{{lemma}}
  {finish}
  ]], {
    body = i(1),
    finish = i(0),
  })),

  -- Proof
  s("pf", fmt([[
  \begin{{proof}}
  {body}
  \end{{proof}}
  {finish}
  ]], {
    body = i(1),
    finish = i(0),
  })),

  -- Corollary
  s("cor", fmt([[
  \begin{{corollary}}
  {body}
  \end{{corollary}}
  {finish}
  ]], {
    body = i(1),
    finish = i(0),
  })),

  -- Problem
  s("prob", fmt([[
  \begin{{problem}}
  {body}
  \end{{problem}}
  {finish}
  ]], {
    body = i(1),
    finish = i(0),
  })),

  -- Definition
  s("def", fmt([[
  \begin{{definition}}
  {body}
  \end{{definition}}
  {finish}
  ]], {
    body = i(1),
    finish = i(0),
  })),

  -- Conjecture
  s("conj", fmt([[
  \begin{{conjecture}}
  {body}
  \end{{conjecture}}
  {finish}
  ]], {
    body = i(1),
    finish = i(0),
  })),

  -- Align
  s("ali", fmt([[
  \begin{{align}}
  {body}
  \end{{align}}
  {finish}
  ]], {
    body = i(1),
    finish = i(0),
  })),



  ---------------------------------------------------------------------------
  -- Fast math autosnippets: ;namespace key;
  ---------------------------------------------------------------------------

  -- Quantum / Dirac notation
  autosnip(";qk;", fmt("\\ket{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  })),

  autosnip(";qb;", fmt("\\bra{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  })),

  autosnip(";qkb;", fmt("\\ketbra{{{ket}}}{{{bra}}}{finish}", {
    ket = i(1),
    bra = i(2),
    finish = i(0),
  })),

  autosnip(";qbk;", fmt("\\braket{{{bra}}}{{{ket}}}{finish}", {
    bra = i(1),
    ket = i(2),
    finish = i(0),
  })), 

  -- Trace
  autosnip(";tr;", fmt("\\tr{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  })),

  autosnip(";trs;", fmt("\\tr[{sub}]{{{body}}}{finish}", {
    sub = i(1),
    body = i(2),
    finish = i(0),
  })),

  -- Delimiters using your custom macros
  autosnip(";dp;", fmt("\\paren{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  })),

  autosnip(";db;", fmt("\\brak{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  })),

  autosnip(";da;", fmt("\\abs{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  })),
  --- add sup and super scripts
  autosnip(";dn;", fmt("\\norm{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  })),
  autosnip(";dc;", fmta([[\{<body>\}<finish>]], {
    body = i(1),
    finish = i(0),
  })),

  -- Quantum
  autosnip(";qk0;", t("\\ket{0}")),
  autosnip(";qk1;", t("\\ket{1}")),
  autosnip(";qkp;", t("\\ket{+}")),
  autosnip(";qkm;", t("\\ket{-}")),
  autosnip(";qkpsi;", t("\\ket{\\psi}")),
  autosnip(";qkphi;", t("\\ket{\\phi}")),
  autosnip(";qb0;", t("\\bra{0}")),
  autosnip(";qb1;", t("\\bra{1}")),
  autosnip(";qbp;", t("\\bra{+}")),
  autosnip(";qbm;", t("\\bra{-}")),
  autosnip(";qbpsi;", t("\\bra{\\psi}")),
  autosnip(";qbphi;", t("\\bra{\\phi}")),
  autosnip(";qkb0;", t("\\ketbraq{0}")),
  autosnip(";qkb1;", t("\\ketbraq{1}")),
  autosnip(";ad;", t("^{\\dagger}")),

  -- Greek lowercase
  autosnip(";ga;", t("\\alpha")),
  autosnip(";gb;", t("\\beta")),
  autosnip(";gg;", t("\\gamma")),
  autosnip(";gd;", t("\\delta")),
  autosnip(";ge;", t("\\epsilon")),
  autosnip(";gz;", t("\\zeta")),
  autosnip(";gh;", t("\\eta")),
  autosnip(";gt;", t("\\theta")),
  autosnip(";gi;", t("\\iota")),
  autosnip(";gk;", t("\\kappa")),
  autosnip(";gl;", t("\\lambda")),
  autosnip(";gm;", t("\\mu")),
  autosnip(";gn;", t("\\nu")),
  autosnip(";gx;", t("\\xi")),
  autosnip(";gp;", t("\\psi")),
  autosnip(";gf;", t("\\phi")),
  autosnip(";go;", t("\\omega")),
  autosnip(";gr;", t("\\rho")),
  autosnip(";gs;", t("\\sigma")),

  -- Greek uppercase
  autosnip(";gG;", t("\\Gamma")),
  autosnip(";gD;", t("\\Delta")),
  autosnip(";gT;", t("\\Theta")),
  autosnip(";gL;", t("\\Lambda")),
  autosnip(";gX;", t("\\Xi")),
  autosnip(";gP;", t("\\Psi")),
  autosnip(";gF;", t("\\Phi")),
  autosnip(";gO;", t("\\Omega")),

  -- Greek variants
  autosnip(";gve;", t("\\varepsilon")),
  autosnip(";gvt;", t("\\vartheta")),
  autosnip(";gvk;", t("\\varkappa")),
  autosnip(";gvpi;", t("\\varpi")),
  autosnip(";gvr;", t("\\varrho")),
  autosnip(";gvs;", t("\\varsigma")),
  autosnip(";gvf;", t("\\varphi")),

  -- Common structures
  autosnip(";ff;", fmt("\\frac{{{num}}}{{{den}}}{finish}", {
    num = i(1),
    den = i(2),
    finish = i(0),
  })),

  autosnip(";sq;", fmt("\\sqrt{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  })),

  autosnip(";prod;", fmt("\\prod_{{{lower}}}^{{{upper}}} {body}{finish}", {
    lower = i(1),
    upper = i(2),
    body = i(3),
    finish = i(0),
  })),

  autosnip(";sum;", fmt("\\sum_{{{lower}}}^{{{upper}}} {body}{finish}", {
    lower = i(1),
    upper = i(2),
    body = i(3),
    finish = i(0),
  })),
  autosnip(";int;", fmt("\\int_{{{lower}}}^{{{upper}}} {body}{finish}", {
    lower = i(1),
    upper = i(2),
    body = i(3),
    finish = i(0),
  })), 

  -- Operators / relations
  autosnip(";dd;", t("\\, d")),
  autosnip(";pd;", t("\\partial")),
  autosnip(";na;", t("\\nabla")),

  autosnip(";oc;", t("\\cdot")),
  autosnip(";ox;", t("\\times")),
  autosnip(";ot;", t("\\ot")),
  autosnip(";oT;", t("\\oT")),
  autosnip(";op;", t("\\op")),
  autosnip(";oP;", t("\\oP")),

  autosnip(";le;", t("\\leq")),
  autosnip(";ge;", t("\\geq")),
  autosnip(";ne;", t("\\neq")),
  autosnip(";ap;", t("\\approx")),
  autosnip(";to;", t("\\to")),
  autosnip(";map;", t("\\mapsto")),

  autosnip(";in;", t("\\in")),
  autosnip(";nin;", t("\\not\\in")),
  autosnip(";sub;", t("\\subset")),
  autosnip(";subq;", t("\\subseteq")),

  -- Accents
  autosnip(";ah;", fmt("\\hat{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  })),
  autosnip(";awh;", fmt("\\widehat{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  })),
  autosnip(";ac;", fmt("\\check{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  })),
  autosnip(";ab;", fmt("\\bar{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  })),
  autosnip(";ad;", fmt("\\dot{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  })),
  autosnip(";add;", fmt("\\ddot{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  })),
  autosnip(";at;", fmt("\\tilde{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  })),
  autosnip(";awt;", fmt("\\widetilde{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  }))
  ,autosnip(";av;", fmt("\\vec{{{body}}}{finish}", {
    body = i(1),
    finish = i(0),
  })),


  -- Postfix wrappers: expression:code:
  -- Needs some more debugging
  postsnip(":qk:", "ket"),
  postsnip(":qb:", "bra"),
  postsnip(":p:", "paren"),
  postsnip(":br:", "brak"),
  postsnip(":a:", "abs"),
  postsnip(":n:", "norm"),
  postsnip(":sq:", "sqrt"),
})
