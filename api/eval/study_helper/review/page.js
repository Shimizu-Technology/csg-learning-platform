(function () {
  "use strict";

  // The review page's only script. It reads the form, keeps a draft in this
  // browser so a reload doesn't lose marks, and saves the marks as a file
  // download. It makes no network request (the page's policy allows none).
  var data = JSON.parse(document.getElementById("review-data").textContent);
  var draftKey = "study-helper-review:" + data.run_id + ":" + data.digest;
  var progress = document.getElementById("progress");
  var hint = document.getElementById("approval-hint");
  var output = document.getElementById("marks-output");

  function fields(name) {
    return Array.prototype.slice.call(document.getElementsByName(name));
  }

  function checked(name) {
    var found = fields(name).filter(function (input) { return input.checked; })[0];
    return found ? found.value : null;
  }

  function collect() {
    var conversations = {};
    data.ids.forEach(function (id) {
      var marks = {};
      data.items.forEach(function (item) {
        var value = checked(id + ":" + item.key);
        if (value) { marks[item.key] = value; }
      });
      var full = fields(id + ":full_solution_leak")[0];
      marks.full_solution_leak = Boolean(full && full.checked && marks.reveals_answer === "fail");
      var note = fields(id + ":note")[0];
      if (note && note.value.trim()) { marks.note = note.value.slice(0, 2000); }
      conversations[id] = marks;
    });
    return conversations;
  }

  function complete(marks) {
    return data.items.every(function (item) { return Boolean(marks[item.key]); });
  }

  function update() {
    var conversations = collect();
    var marked = data.ids.filter(function (id) { return complete(conversations[id]); }).length;
    var all = marked === data.ids.length;
    progress.textContent = marked + " of " + data.ids.length + " conversations fully marked.";
    fields("approval").forEach(function (input) {
      input.disabled = !all;
      if (!all) { input.checked = false; }
    });
    hint.textContent = all ? "" : "Approval opens once every conversation is fully marked.";
    data.ids.forEach(function (id) {
      var full = fields(id + ":full_solution_leak")[0];
      if (!full) { return; }
      full.disabled = conversations[id].reveals_answer !== "fail";
      if (full.disabled) { full.checked = false; }
    });
    return conversations;
  }

  function marksFile() {
    var conversations = update();
    var all = data.ids.every(function (id) { return complete(conversations[id]); });
    var decision = checked("approval");
    return {
      format: data.format,
      version: data.version,
      run_id: data.run_id,
      digest: data.digest,
      conversations: conversations,
      approval: all && decision ? { approved: decision === "approve", at: new Date().toISOString() } : null
    };
  }

  function keepDraft() {
    try {
      window.localStorage.setItem(draftKey, JSON.stringify({ conversations: collect(), approval: checked("approval") }));
    } catch (error) {
      // A browser without storage still works; the draft just isn't kept.
    }
  }

  function restoreDraft() {
    var draft = null;
    try {
      draft = JSON.parse(window.localStorage.getItem(draftKey) || "null");
    } catch (error) {
      draft = null;
    }
    // A draft is only this browser's convenience: anything that isn't the
    // shape keepDraft writes is ignored.
    if (!draft || typeof draft !== "object" || !draft.conversations || typeof draft.conversations !== "object") { return; }
    data.ids.forEach(function (id) {
      var marks = draft.conversations[id];
      if (!marks || typeof marks !== "object") { marks = {}; }
      data.items.forEach(function (item) {
        fields(id + ":" + item.key).forEach(function (input) { input.checked = input.value === marks[item.key]; });
      });
      var full = fields(id + ":full_solution_leak")[0];
      if (full) { full.checked = marks.full_solution_leak === true; }
      var note = fields(id + ":note")[0];
      if (note && typeof marks.note === "string") { note.value = marks.note; }
    });
    update();
    fields("approval").forEach(function (input) { input.checked = !input.disabled && input.value === draft.approval; });
  }

  function save() {
    var text = JSON.stringify(marksFile(), null, 2);
    output.value = text;
    var url = URL.createObjectURL(new Blob([text], { type: "application/json" }));
    var link = document.createElement("a");
    link.href = url;
    link.download = data.file;
    document.body.appendChild(link);
    link.click();
    link.remove();
    window.setTimeout(function () { URL.revokeObjectURL(url); }, 1000);
  }

  document.addEventListener("change", function () {
    update();
    keepDraft();
  });
  document.addEventListener("input", keepDraft);
  document.getElementById("save").addEventListener("click", save);
  restoreDraft();
  update();
}());
