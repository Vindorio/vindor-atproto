// The finder page: a form over GET /xrpc/io.vindor.breakin.findNotices.
// Everything shown comes from that public endpoint.

const CERTS = [
  ["small", "A small business"],
  ["wosb", "Woman-owned (WOSB)"],
  ["edwosb", "Econ. disadvantaged woman-owned (EDWOSB)"],
  ["sdvosb", "Service-disabled veteran-owned (SDVOSB)"],
  ["vosb", "Veteran-owned (VOSB)"],
  ["8a", "8(a)"],
  ["hubzone", "HUBZone"],
  ["indian", "Native American-owned"],
];
const STATES = "AL AK AZ AR CA CO CT DE DC FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY NC ND OH OK OR PA PR RI SC SD TN TX UT VT VA WA WV WI WY GU VI".split(" ");

const $ = (id) => document.getElementById(id);
const el = (tag, attrs = {}, ...children) => {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (k === "class") node.className = v; else node.setAttribute(k, v);
  }
  for (const child of children) node.append(child);
  return node;
};

function remembered() {
  try { return JSON.parse(localStorage.getItem("vindor.me") || "null"); } catch { return null; }
}
function remember(me) {
  try { localStorage.setItem("vindor.me", JSON.stringify(me)); } catch {}
}

function setup() {
  const url = new URLSearchParams(location.search);
  const saved = remembered() || { state: "", certifications: ["small"] };
  const state = url.get("state") ?? saved.state;
  const certs = url.has("certifications") ? url.getAll("certifications") : saved.certifications;

  for (const s of STATES) $("state").append(el("option", { value: s }, s));
  $("state").value = state;
  for (const [value, label] of CERTS) {
    const box = el("input", { type: "checkbox", name: "certifications", value });
    box.checked = certs.includes(value);
    $("certs").append(el("label", {}, box, label));
  }
  $("q").value = url.get("q") || "";
  $("finder").addEventListener("submit", (event) => { event.preventDefault(); search(); });
  if ($("q").value.trim()) search();
}

function formParams() {
  const params = new URLSearchParams();
  params.set("q", $("q").value.trim());
  if ($("state").value) params.set("state", $("state").value);
  for (const box of document.querySelectorAll("#certs input:checked")) params.append("certifications", box.value);
  return params;
}

async function search() {
  const params = formParams();
  if (!params.get("q")) return;
  remember({ state: params.get("state") || "", certifications: params.getAll("certifications") });
  history.replaceState(null, "", "?" + params);
  $("status").textContent = "Reading today's open contracts…";
  $("results").replaceChildren();
  params.set("limit", "40");
  try {
    const response = await fetch("/xrpc/io.vindor.breakin.findNotices?" + params);
    if (!response.ok) throw new Error("search failed");
    render(await response.json(), formParams());
  } catch {
    $("status").textContent = "Something went wrong running that search. Try again in a moment.";
  }
}

function render(data, context) {
  const now = data.notices.filter((n) => n.stage === "bidNow");
  const soon = data.notices.filter((n) => n.stage === "upcoming");
  if (data.notices.length === 0) {
    $("status").textContent = "No open contracts match that today. Try a broader word for what you do (\"cleaning\" instead of \"office cleaning\").";
    return;
  }
  $("status").textContent = data.industries.length
    ? "Looking in: " + data.industries.map((i) => `${i.title} (${i.code})`).join(", ") + ", plus any contract with your words in its title."
    : "";
  const out = $("results");
  if (now.length) {
    out.append(el("h2", {}, `Open for bids now (${now.length})`));
    out.append(el("div", { class: "results" }, ...now.map((n) => card(n, context))));
  }
  if (soon.length) {
    out.append(el("h2", {}, `Coming up (${soon.length})`));
    out.append(el("p", { class: "group-note" }, "The agency is still planning these. Replying now is how a small business gets on its radar before the contract is written."));
    out.append(el("div", { class: "results" }, ...soon.map((n) => card(n, context))));
  }
}

function card(found, context) {
  const n = found.notice;
  const link = new URLSearchParams();
  if (context.get("state")) link.set("state", context.get("state"));
  for (const c of context.getAll("certifications")) link.append("certifications", c);
  const href = `/notice/${encodeURIComponent(n.noticeId)}` + (link.toString() ? "?" + link : "");

  const meta = [n.agency && titleCase(n.agency), place(n)].filter(Boolean).join(" · ");
  const node = el("article", { class: "card notice" },
    el("h3", {}, el("a", { href }, n.title)),
    el("p", { class: "meta" }, meta, meta ? " · " : "", el("span", { class: "deadline" }, deadline(n, found))),
  );
  if (found.reasons.length) node.append(el("ul", { class: "why" }, ...found.reasons.map((r) => el("li", {}, r))));
  if (found.cautions.length) node.append(el("ul", { class: "watch" }, ...found.cautions.map((r) => el("li", {}, r))));

  const tags = el("div", { class: "tags" });
  // The range is worth showing only when a reason hasn't already said it.
  const priced = found.reasons.some((r) => r.startsWith("Similar awards"));
  if (found.prices && !priced) tags.append(el("span", { class: "tag plain" }, `Similar work: ${money(found.prices.median)} median (${money(found.prices.low)}–${money(found.prices.high)})`));
  if (found.teammates > 0) tags.append(el("span", { class: "tag" }, `${found.teammates} looking for teammates`));
  if (found.needsPartner.length) tags.append(el("span", { class: "tag warn" }, "Needs a partner to lead"));
  if (tags.children.length) node.append(tags);
  return node;
}

function place(n) {
  return [n.city && titleCase(n.city), n.state].filter(Boolean).join(", ");
}

function deadline(n, found) {
  if (!n.responseDeadline) return "No deadline listed";
  const [y, m, d] = n.responseDeadline.slice(0, 10).split("-").map(Number);
  const date = new Date(y, m - 1, d).toLocaleDateString(undefined, { month: "short", day: "numeric" });
  const left = found.daysLeft;
  const when = left === 0 ? "today" : left === 1 ? "tomorrow" : `in ${left} days`;
  return left === undefined ? `Closes ${date}` : `Closes ${when} (${date})`;
}

function money(amount) {
  if (amount >= 1e9) return "$" + trim(amount / 1e9) + "B";
  if (amount >= 1e6) return "$" + trim(amount / 1e6) + "M";
  if (amount >= 1e3) return "$" + Math.round(amount / 1e3) + "K";
  return "$" + Math.round(amount);
}
const trim = (x) => (Math.round(x * 10) / 10).toString();

// Agency and city names arrive in capitals; soften them for reading.
function titleCase(text) {
  if (text !== text.toUpperCase()) return text;
  return text.toLowerCase().replace(/\b[a-z]/g, (c) => c.toUpperCase()).replace(/\b(Of|The|And|For)\b/g, (w) => w.toLowerCase());
}

setup();
