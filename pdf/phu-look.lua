--[[
  phu-look.lua: the notes look for code and callouts (HTML and PDF).

  - Code output: ordinary print()/cat()/display output that looks like an
    array, a data frame or a loop's table is typeset; the rest stays
    console text tagged "out" (phu-output.lua, vendored from doc-kit).
  - PDF: code cells get their language tag; callouts become phucallout
    (label in the margin), both defined in preamble.tex.
  - Reports in a book (ported from doc-kit's phu.lua, stage 5). A report
    (phu-report: true, doc-kit's report template) renders on its own, and a
    book can list it as a chapter: its title becomes the chapter title and
    its sections (# ...) move one level down. HTML renders each chapter as
    its own page, where Quarto shows the report's subtitle, author, date and
    abstract. The PDF is one document; Quarto marks where each file starts
    (quarto-file-metadata) and leaves the chapter's front matter in a
    .quarto-title-block code block, which becomes the report's header here
    (phureport), and the report's bibliography is added to the book's.
  Code itself is never changed.
--]]
local output = dofile(quarto.utils.resolve_path("phu-output.lua"))

local function is_latex() return quarto.doc.is_format("latex") end

local function latex_inlines(inlines)
  return (pandoc.write(pandoc.Pandoc({ pandoc.Plain(inlines) }), "latex"):gsub("%s+$", ""))
end

local function as_blocks(x)
  local kind = pandoc.utils.type(x)
  if kind == "Block" then return pandoc.Blocks({ x }) end
  if kind == "Inlines" or kind == "Inline" then return pandoc.Blocks({ pandoc.Plain(x) }) end
  return pandoc.Blocks(x or {})
end

-- reports in a book ------------------------------------------------------
local function truthy(v)
  return v == true or pandoc.utils.stringify(v or "") == "true"
end

-- The JSON in Quarto's <!-- quarto-file-metadata: base64 --> marker
local function file_marker(b)
  local raw = b.t == "RawBlock" and b
    or b.t == "Para" and #b.content == 1 and b.content[1].t == "RawInline" and b.content[1]
  local data = raw and raw.format == "html" and
    raw.text:match("^<!%-%- quarto%-file%-metadata: (%S+) %-%->$")
  if not data then return nil end
  local ok, info = pcall(function() return quarto.json.decode(quarto.base64.decode(data)) end)
  return ok and info or nil
end

local function shift_headers(blocks)
  return pandoc.Blocks(blocks):walk({ Header = function(h)
    h.level = h.level + 1
    return h
  end })
end

local MONTHS = { "January", "February", "March", "April", "May", "June", "July",
  "August", "September", "October", "November", "December" }

-- "2026-10-01" / today -> "October 1, 2026", as Quarto shows dates
local function long_date(s)
  if s == "today" or s == "now" or s == "last-modified" then s = os.date("%Y-%m-%d") end
  local y, m, d = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)")
  if not y then return s end
  return ("%s %d, %s"):format(MONTHS[tonumber(m)], tonumber(d), y)
end

local function author_names(author)
  local list = pandoc.utils.type(author) == "List" and author or { author }
  local out = {}
  for _, a in ipairs(list) do
    local name = pandoc.utils.type(a) == "table" and a.name or a
    if pandoc.utils.type(name) == "table" then -- name: {given, family} or {literal}
      name = name.literal or pandoc.utils.stringify(name.given or "") .. " " ..
        pandoc.utils.stringify(name.family or "")
    end
    name = pandoc.utils.stringify(name or ""):match("^%s*(.-)%s*$")
    if name ~= "" then table.insert(out, name) end
  end
  return out
end

-- doc-kit's phunotes.sty defines phureport, and _sync-look.py will bring it
-- into preamble.tex; until then (and only then) it is defined here
local PHUREPORT = [[
\makeatletter
\newcommand*\phu@defreport{%
  \newenvironment{phureport}[2]{%
    \par\vspace*{-1.2\baselineskip}%
    \if\relax\detokenize{##1}\relax\else
      {\raggedright\large\itshape\color{inkSoft}##1\par}\vspace{.3\baselineskip}\fi
    \if\relax\detokenize{##2}\relax\else
      {\raggedright\color{inkFaint}\phulabel{##2}\par}\fi
    \vspace{.7\baselineskip}%
    \begingroup\small\leftskip=2em\rightskip=2em\relax
  }{\par\endgroup\vspace{.2\baselineskip}}%
  \newcommand*\phureportabstract{%
    {\color{inkFaint}\phulabel{Abstract}}\par\nobreak\vspace{.2\baselineskip}}}
\AtBeginDocument{\@ifundefined{phureport}{\phu@defreport}{}}
\makeatother
]]

-- The report's subtitle, "authors · date" and abstract under the chapter
-- title (Quarto's own block shows only subtitle and abstract)
local function report_header(meta)
  local line = table.concat(author_names(meta.author), ", ")
  if meta.date then
    local date = long_date(pandoc.utils.stringify(meta.date))
    line = line == "" and date or line .. " · " .. date
  end
  local abstract = meta.abstract and as_blocks(meta.abstract) or pandoc.Blocks({})
  local blocks = pandoc.Blocks({ pandoc.RawBlock("latex", ("\\begin{phureport}{%s}{%s}"):format(
    meta.subtitle and latex_inlines(meta.subtitle) or "", latex_inlines(pandoc.Inlines(line)))) })
  if #abstract > 0 then blocks:insert(pandoc.RawBlock("latex", "\\phureportabstract")) end
  blocks:extend(abstract)
  blocks:insert(pandoc.RawBlock("latex", "\\end{phureport}"))
  return blocks
end

local function as_list(v)
  if v == nil then return pandoc.List() end
  return pandoc.utils.type(v) == "List" and v or pandoc.List({ v })
end

-- Quarto's book: HTML renders each chapter alone (the report's metadata is
-- the document's), the PDF is one document holding every chapter.
local function reports_in_book(doc)
  local meta = doc.meta
  if not meta.book then return nil end
  if truthy(meta["phu-report"]) then
    doc.blocks = shift_headers(doc.blocks)
    return doc
  end
  if not is_latex() then return nil end
  local out, found, in_report, dir = pandoc.Blocks({}), false, false, "."
  local bibs = as_list(meta.bibliography)
  for _, b in ipairs(doc.blocks) do
    local marker = file_marker(b)
    if marker and marker.bookItemType then -- the next chapter (or part, appendix)
      in_report, dir = false, marker.resourceDir or "."
      out:insert(b)
    elseif b.t == "Div" and b.classes:find_if(function(c) return c:match("^quarto%-book%-") end) then
      in_report = false
      out:insert(b)
    elseif b.t == "CodeBlock" and b.classes:includes("quarto-title-block") then
      local fm = pandoc.read(b.text, "markdown").meta
      if truthy(fm["phu-report"]) then
        found, in_report = true, true
        out:extend(report_header(fm))
        for _, bib in ipairs(as_list(fm.bibliography)) do
          bibs:insert(pandoc.path.normalize(pandoc.path.join({ dir, pandoc.utils.stringify(bib) })))
        end
      else
        out:insert(b)
      end
    else
      out:extend(in_report and shift_headers({ b }) or { b })
    end
  end
  if not found then return nil end
  quarto.doc.include_text("in-header", PHUREPORT)
  doc.blocks = out
  if #bibs > 0 then
    local seen, unique = {}, pandoc.List()
    for _, bib in ipairs(bibs) do
      local path = pandoc.utils.stringify(bib)
      if not seen[path] then
        seen[path] = true
        unique:insert(pandoc.MetaString(path))
      end
    end
    doc.meta.bibliography = unique
  end
  return doc
end

return {
  {
    Div = function(el)
      local latex = is_latex()
      if el.classes:includes("cell") then
        if not latex then return nil end
        local out = {}
        for _, b in ipairs(el.content) do
          if b.t == "CodeBlock" and b.classes:includes("cell-code") and b.classes[1] ~= "cell-code" then
            out[#out + 1] = pandoc.RawBlock("latex", "\\phucodelang{" .. b.classes[1] .. "}")
          end
          out[#out + 1] = b
        end
        el.content = out
        return el
      end
      return output.transform(el, latex)
    end,
    Callout = function(el)
      if not is_latex() then return nil end
      local title = el.title and latex_inlines(pandoc.utils.blocks_to_inlines(as_blocks(el.title))) or ""
      local blocks = pandoc.Blocks({ pandoc.RawBlock("latex",
        "\\begin{phucallout}{" .. (el.type or "note") .. "}{" .. title .. "}") })
      blocks:extend(as_blocks(el.content))
      blocks:insert(pandoc.RawBlock("latex", "\\end{phucallout}"))
      return blocks
    end,
  },
  { Pandoc = reports_in_book },
}
