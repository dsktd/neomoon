// What this browser has opened, as path -> second: the site itself keeps nothing. What was there before its first visit
// counts as read.
const now = () => Math.floor(Date.now() / 1000);
const read = JSON.parse(localStorage.getItem("read") ?? "null") ?? {
  since: now(),
};
const keep = (path) => {
  if (path) read[path] = now();
  localStorage.setItem("read", JSON.stringify(read));
};
const mark = () => {
  for (const link of document.querySelectorAll("a[data-changed]"))
    link.classList.toggle(
      "unread",
      Number(link.dataset.changed) >
        (read[decodeURI(link.pathname)] ?? read.since),
    );
};
keep(document.querySelector("[data-document]") && decodeURI(location.pathname));
mark();
document.addEventListener("click", (event) => {
  const link = event.target.closest("a[data-changed]");
  if (link) keep(decodeURI(link.pathname));
});
document.addEventListener("auxclick", (event) => {
  const link = event.target.closest("a[data-changed]");
  if (link && event.button === 1) keep(decodeURI(link.pathname));
});
// back to the list: the browser may show it as it was left
addEventListener("pageshow", () => {
  Object.assign(read, JSON.parse(localStorage.getItem("read")));
  mark();
});
