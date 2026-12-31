// Counts visits in PostHog (EU), beside Umami until the two have been compared (FLY-124).
// "How this website counts visits" in index.html promises what this file does: change both or neither.
const refused =
  navigator.globalPrivacyControl === true ||
  [navigator.doNotTrack, window.doNotTrack].some((value) => value === "1" || value === "yes");

// Only on the live name, so a local copy stays out of the numbers. With Do Not Track or Global
// Privacy Control nothing is loaded and nothing is sent.
if (location.hostname === "flyhigh.turtlebyte.in" && !refused) {
  // Clicks made before the library has loaded are sent once it has.
  const waiting = [];
  let send = (...click) => waiting.push(click);
  document.addEventListener("click", (event) => {
    const link = event.target.closest?.("[data-umami-event]");
    if (link) send(link.dataset.umamiEvent, { place: link.dataset.umamiEventPlace });
  });

  import("./posthog-js.js").then(({ posthog }) => {
    posthog.init("phc_x9MUuTkQFBK7gPttmp5gqzEhhighSDqW9xts92S59pQK", {
      api_host: "https://eu.i.posthog.com",
      // No cookies, nothing in the browser's storage, no visitor profiles.
      cookieless_mode: "always",
      person_profiles: "never",
      respect_dnt: true,
      capture_pageview: true,
      capture_pageleave: true,
      autocapture: false,
      rageclick: false,
      capture_dead_clicks: false,
      capture_heatmaps: false,
      capture_performance: false,
      capture_exceptions: false,
      disable_scroll_properties: true,
      disable_session_recording: true,
      disable_surveys: true,
      disable_external_dependency_loading: true,
      advanced_disable_flags: true,
    });
    // The link may leave the page at once: a beacon still arrives.
    send = (name, properties) =>
      posthog.capture(name, properties, { send_instantly: true, transport: "sendBeacon" });
    waiting.forEach((click) => send(...click));
  });
}
