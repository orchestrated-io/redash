// Jest shim: decode-uri-component@0.5.x is ESM-only; query-string still requires() it under Jest.
function decodeUriComponent(encodedURI) {
  return decodeURIComponent(encodedURI.replace(/\+/g, " "));
}

module.exports = decodeUriComponent;
module.exports.default = decodeUriComponent;
