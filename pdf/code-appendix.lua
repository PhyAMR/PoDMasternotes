--[[
  code-appendix.lua: in the PDF, move the code of every executed cell to a
  final "Code" appendix and leave a numbered, linked reference in the text.

  On only when the document's metadata says so (front matter, or a book's
  _quarto.yml):
      code-appendix: true
  HTML and every other format are left alone (there the code stays folded
  in place).

  - What moves: the code of Quarto cells (```{python}, ```{r}, ...). Their
    outputs (figures, printed text) stay where they are. Plain fenced code
    (```python, not executed) is part of the prose and stays too.
  - In the text, where the code was:  CODE 5.1 · p. 141  (a link)
  - In the appendix: the code grouped by chapter (books; a report listed as
    a chapter is one) or section (reports on their own), each block with
    its number, the figure it draws (if any) and
    a link back to its page. ("Code 5.1" rather than "Listing 5.1", which
    Quarto uses for captioned `lst-` listings; those stay in the text.)
  - Keep one cell's code inline with `#| classes: keep-code`.
  - The appendix goes before a final References chapter (the one holding
    the `#refs` div); otherwise it is the last thing in the document.
  Must run before phu.lua, which tags the code blocks left in cells
  (_extension.yml lists it first). Master's Notes pipeline vendors this
  file (Notes/pdf/_sync-look.py) and runs it before phu-look.lua.
--]]

local HEADER = [[
\makeatletter
\@ifundefined{c@chapter}
  {\newcounter{phucode}\renewcommand*\thephucode{\arabic{phucode}}}
  {\newcounter{phucode}[chapter]\renewcommand*\thephucode{\thechapter.\arabic{phucode}}}
\newif\ifphu@inappendix
\AtBeginDocument{%
  % fallbacks for a preamble without phunotes (it defines all three)
  \providecommand*\phulabel{\textsc}%
  \providecommand*\phucodelang{\@gobble}%
  \ifcsname\string\color@inkFaint\endcsname\else\colorlet{inkFaint}{black!55}\fi
  \let\phu@origappendix\appendix
  \def\appendix{\global\phu@inappendixtrue\phu@origappendix}}
% switch to appendix numbering unless the document already did
\newcommand*\phucodeappendix{\ifphu@inappendix\else\appendix\fi}
% in the text, where the code was
\newcommand*\phucoderef[1]{%
  \par\addvspace{2pt}\noindent\refstepcounter{phucode}\label{phucode:src:#1}%
  {\footnotesize\color{inkFaint}\phulabel{code}\enspace
   \hyperref[phucode:lst:#1]{\thephucode\enspace\textperiodcentered\enspace p.~\pageref*{phucode:lst:#1}}}\par}
% new page unless #1 is left on this one (needspace.sty's test). A heading
% must not end a page: the frame of the code (mdframed) then breaks badly
% and leaves a blank page. Skipped right after a heading, which checked.
\newcommand*\phu@needspace[1]{%
  \par
  \if@nobreak\else
    \penalty-100\relax
    \dimen@\pagegoal \advance\dimen@-\pagetotal
    \ifdim\dimen@<#1\relax \ifdim\dimen@>\z@\vfil\fi \penalty-\@M\fi
  \fi}
% in the appendix, above the code of one chapter (book) or section (report):
% #1 its number (empty if unnumbered), #2 its title
\newcommand*\phucodegroup[2]{%
  \phu@needspace{8\baselineskip}%
  \@ifundefined{c@chapter}
    {\subsection*{\if\relax\detokenize{#1}\relax\else Section~#1\quad\fi #2}}
    {\section*{\if\relax\detokenize{#1}\relax\else Chapter~#1\quad\fi #2}}}
% in the appendix, above a code block: #1 id, #2 what it draws (or empty)
\newcommand*\phucodelisting[2]{%
  \phu@needspace{5\baselineskip}%
  \par\addvspace{\medskipamount}\noindent\phantomsection\label{phucode:lst:#1}%
  \phulabel{Code}~\ref*{phucode:src:#1}\hfill
  {\footnotesize\color{inkFaint}#2\hyperref[phucode:src:#1]{from p.~\pageref*{phucode:src:#1}}}%
  \par\nopagebreak}
\makeatother
]]

local INTRO = "The code of every computational cell in this document, in the order it "
  .. "appears. Each block carries the number shown in the text where its output is, "
  .. "and links back to that page."

local function enabled(meta)
  local v = meta["code-appendix"]
  if v == nil then return false end
  if type(v) == "boolean" then return v end
  return pandoc.utils.stringify(v) == "true"
end

local function latex(inlines)
  return (pandoc.write(pandoc.Pandoc({ pandoc.Plain(inlines) }), "latex"):gsub("%s+$", ""))
end

-- A cell with `#| label: fig-x` writes its plot to .../fig-x-output-1.pdf;
-- the label is not on the cell itself at this stage, so read it from there.
local function figure_label(cell)
  local label
  cell:walk({
    Image = function(img)
      label = label or img.src:match("(fig%-[%w_%-]-)%-output%-%d+%.%w+$")
    end,
  })
  return label
end

local function truthy(v)
  return v == true or pandoc.utils.stringify(v or "") == "true"
end

-- Quarto's <!-- quarto-file-metadata: base64 --> marker where a book's next
-- chapter (or part, appendix) starts
local function starts_book_item(b)
  local raw = b.t == "RawBlock" and b
    or b.t == "Para" and #b.content == 1 and b.content[1].t == "RawInline" and b.content[1]
  local data = raw and raw.format == "html" and
    raw.text:match("^<!%-%- quarto%-file%-metadata: (%S+) %-%->$")
  if not data then
    return b.t == "Div" and b.classes:find_if(function(c) return c:match("^quarto%-book%-") end) ~= nil
  end
  local ok, info = pcall(function() return quarto.json.decode(quarto.base64.decode(data)) end)
  return ok and info and info.bookItemType ~= nil
end

return {
  {
    Pandoc = function(doc)
      if not quarto.doc.is_format("latex") or not enabled(doc.meta) then return nil end

      -- A report in a book (phu-report: true) comes as its chapter title, a
      -- .quarto-title-block code block with its front matter, then its own
      -- `#` sections, which phu.lua moves one level down only later: its
      -- code belongs to the chapter its title starts.
      local listings, chapter, n, in_report = {}, nil, 0, false

      local function is_cell_code(b)
        return b.t == "CodeBlock" and b.classes:includes("cell-code")
      end

      -- ref: false when the caller places the reference itself
      local function take_code(cell, ref)
        local code, rest = {}, pandoc.Blocks({})
        for _, b in ipairs(cell.content) do
          if is_cell_code(b) then
            code[#code + 1] = b
          else
            rest:insert(b)
          end
        end
        if #code == 0 then return cell end
        n = n + 1
        listings[#listings + 1] = { id = tostring(n), code = code,
                                    figure = figure_label(cell), chapter = chapter }
        if ref ~= false then
          rest:insert(1, pandoc.RawBlock("latex", "\\phucoderef{" .. n .. "}"))
        end
        cell.content = rest
        return cell
      end

      local function walk(blocks)
        local out = pandoc.Blocks({})
        for _, b in ipairs(blocks) do
          if starts_book_item(b) then in_report = false end
          if b.t == "Header" and b.level == 1 then
            if not in_report then chapter = b end
          elseif b.t == "CodeBlock" and b.classes:includes("quarto-title-block") then
            in_report = truthy(pandoc.read(b.text, "markdown").meta["phu-report"])
          elseif b.t == "Div" then
            if b.classes:includes("cell") and not b.classes:includes("keep-code") then
              b = take_code(b)
            else
              -- A figure with subfigures (fig-subcap + layout) arrives as
              -- Quarto's float node holding the cell's code in an unclassed
              -- Div, without the cell class. Inside, the reference would
              -- take a panel of the layout: it goes before the figure,
              -- where Quarto would have put the code.
              if b.attributes["__quarto_custom"] then
                local before = n
                for _, inner in ipairs(b.content) do
                  if inner.t == "Div" and #inner.classes == 0 and inner.content:find_if(is_cell_code) then
                    take_code(inner, false)
                  end
                end
                if n > before then out:insert(pandoc.RawBlock("latex", "\\phucoderef{" .. n .. "}")) end
              end
              b.content = walk(b.content)
            end
          elseif b.t == "BulletList" or b.t == "OrderedList" then
            -- cells indented inside list items
            for k, item in ipairs(b.content) do b.content[k] = walk(item) end
          elseif b.t == "BlockQuote" then
            b.content = walk(b.content)
          end
          out:insert(b)
        end
        return out
      end

      doc.blocks = walk(doc.blocks)
      if #listings == 0 then return doc end
      quarto.doc.include_text("in-header", HEADER)

      local app = pandoc.Blocks({
        pandoc.RawBlock("latex", "\\phucodeappendix"),
        pandoc.Header(1, "Code", pandoc.Attr("code-appendix")),
      })
      app:extend(pandoc.read(INTRO, "markdown").blocks)
      local shown
      for _, l in ipairs(listings) do
        if l.chapter and l.chapter ~= shown then
          shown = l.chapter
          local h = l.chapter
          local num = (h.identifier ~= "" and not h.classes:includes("unnumbered"))
            and ("\\ref{" .. h.identifier .. "}") or ""
          app:insert(pandoc.RawBlock("latex", "\\phucodegroup{" .. num .. "}{" .. latex(h.content) .. "}"))
        end
        local what = l.figure
          and ("Figure~\\ref{" .. l.figure .. "}\\enspace\\textperiodcentered\\enspace ") or ""
        app:insert(pandoc.RawBlock("latex", "\\phucodelisting{" .. l.id .. "}{" .. what .. "}"))
        for _, c in ipairs(l.code) do
          if c.classes[1] ~= "cell-code" then
            app:insert(pandoc.RawBlock("latex", "\\phucodelang{" .. c.classes[1] .. "}"))
          end
          app:insert(c)
        end
      end

      -- Before a final References chapter, else at the end.
      local at = #doc.blocks + 1
      for i = #doc.blocks, 1, -1 do
        local b = doc.blocks[i]
        if b.t == "Header" and b.level == 1 then
          for j = i, #doc.blocks do
            local d = doc.blocks[j]
            if d.t == "Div" and d.identifier == "refs" then
              at = i
              local prev = doc.blocks[i - 1]
              if prev and prev.t == "RawBlock" and prev.text:match("^<!%-%- quarto%-file%-metadata") then
                at = i - 1
              end
              break
            end
          end
          break
        end
      end
      for k = #app, 1, -1 do doc.blocks:insert(at, app[k]) end
      return doc
    end,
  },
}
