// Prism runs in manual mode so each example is highlighted exactly once.
if (window.Prism) {
  Prism.languages.gdshader = Prism.languages.extend("glsl", {});
  Prism.languages.insertBefore("gdshader", "keyword", {
    directive: /\b(?:shader_type|render_mode|spatial|instance|group_uniforms|hint_\w+|source_color)\b/,
    builtin: /\b[A-Z][A-Z0-9_]*\b/
  });
  Prism.languages.insertBefore("gdscript", "keyword", {
    annotation: /@\w+/,
    builtin: /\b[A-Z][a-z]\w*\b/
  });
  for (const code of document.querySelectorAll("pre code")) {
    const shader = code.dataset.example?.endsWith(".gdshader");
    code.classList.add(shader ? "language-gdshader" : "language-gdscript");
    Prism.highlightElement(code);
  }
}