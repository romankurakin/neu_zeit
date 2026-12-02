export const csrfToken = () => {
  const meta = document.querySelector("meta[name='csrf-token']");
  if (!(meta instanceof HTMLMetaElement) || meta.content === "") {
    throw new Error("Missing CSRF token");
  }
  return meta.content;
};
