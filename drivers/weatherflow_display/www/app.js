/* WeatherFlow Display: the weather page behind the Display's Experience button.
 *
 * The Display driver does all the formatting: every value in the model is a display-ready string, so this page
 * does no unit or time maths. It only talks to its driver through the Navigator JS API:
 *   page -> driver  C4.sendCommand(HELLO, {page}) every 3 s until answered, then PING {page, rev} every 15 s.
 *   driver -> page  C4:SendDataToUI(STATE, {json = {device, page, rev, model}}), arriving in onDataToUi().
 *
 * Written for Gecko/Firefox 96 (T3/T4) and the mobile apps' web views: plain ES5-style JS, no build step.
 * Runs under node too (test/page/bridge_test.mjs): with no document it only defines WxPage.
 */
(function (root) {
  "use strict";

  /** The page-link command names, in one place. */
  var CMD = {
    HELLO: "WX_PAGE_HELLO",
    PING: "WX_PAGE_PING",
    STATE: "WX_PAGE_STATE",
  };
  var HELLO_MS = 3000;
  var PING_MS = 15000;

  /** Every asset URL is fully qualified: the mobile app away from home needs it. */
  var ASSET_ROOT = "controller://driver/weatherflow_display/";
  var ICON_ROOT = ASSET_ROOT + "icons/weather/";
  var DASH = "—";

  function log() {
    if (root.console && root.console.log) {
      root.console.log.apply(root.console, ["[weather]"].concat([].slice.call(arguments)));
    }
  }

  // Page link

  /** The text of a param value: a string, or {static: string} as Broker sometimes wraps it. */
  function paramText(value) {
    if (typeof value === "string") {
      return value;
    }
    if (value && typeof value === "object" && typeof value["static"] === "string") {
      return value["static"];
    }
    return null;
  }

  /**
   * Unwraps a DataToUI envelope, {devicecommand: {command, params: {param: [{name, value}]}}}, given as an object
   * or its JSON text. Returns {command, params: {name: text}}, or null for anything else.
   */
  function unwrap(response) {
    var o = response;
    if (typeof o === "string") {
      try {
        o = JSON.parse(o);
      } catch (e) {
        return null;
      }
    }
    var dc = o && typeof o === "object" ? o.devicecommand : null;
    if (!dc || typeof dc !== "object" || typeof dc.command !== "string") {
      return null;
    }
    var list = dc.params && dc.params.param;
    if (list && !Array.isArray(list)) {
      list = [list];
    }
    var params = {};
    for (var i = 0; list && i < list.length; i++) {
      var p = list[i];
      if (p && typeof p.name === "string") {
        var text = paramText(p.value);
        if (text !== null) {
          params[p.name] = text;
        }
      }
    }
    return { command: dc.command, params: params };
  }

  /** The WX_PAGE_STATE payload in a DataToUI, or null when it is anything else. */
  function pageState(response) {
    var msg = unwrap(response);
    if (!msg || msg.command !== CMD.STATE || typeof msg.params.json !== "string") {
      return null;
    }
    var state;
    try {
      state = JSON.parse(msg.params.json);
    } catch (e) {
      return null;
    }
    if (!state || typeof state !== "object" || !state.model || typeof state.model !== "object") {
      return null;
    }
    return state;
  }

  function newPageId() {
    return "p" + new Date().getTime().toString(36) + Math.floor(Math.random() * 1e9).toString(36);
  }

  /**
   * The conversation with the driver.
   * @param c4 the Navigator's C4 object (sendCommand, subscribeToDataToUi)
   * @param onModel called with each model to show
   * @param timers {setTimeout, clearTimeout}
   * @param pageId optional fixed id (tests)
   */
  function createLink(c4, onModel, timers, pageId) {
    var link = {
      page: pageId || newPageId(),
      device: null,
      rev: null,
      timer: null,
    };

    function send(name, params) {
      try {
        c4.sendCommand(name, JSON.stringify(params), true, true);
      } catch (e) {
        log("sendCommand failed", name, String(e));
      }
    }

    function schedule(fn, ms) {
      if (link.timer !== null) {
        timers.clearTimeout(link.timer);
      }
      link.timer = timers.setTimeout(fn, ms);
    }

    function hello() {
      if (link.device !== null) {
        return;
      }
      send(CMD.HELLO, { page: link.page });
      schedule(hello, HELLO_MS);
    }

    function ping() {
      send(CMD.PING, { page: link.page, rev: link.rev });
      schedule(ping, PING_MS);
    }

    /** Handles one onDataToUi. Returns true when it showed a model. */
    link.receive = function (response) {
      var state = pageState(response);
      if (!state) {
        return false;
      }
      var rev = Number(state.rev);
      if (link.device === null) {
        // Only the answer to our own hello: other pages' answers and broadcast pushes come from drivers we
        // haven't heard from yet.
        if (state.page === null || state.page === undefined || String(state.page) !== link.page) {
          return false;
        }
        link.device = String(state.device);
        link.rev = rev;
        onModel(state.model);
        schedule(ping, PING_MS);
        return true;
      }
      if (String(state.device) !== link.device) {
        return false;
      }
      if (state.page !== null && state.page !== undefined && String(state.page) !== link.page) {
        return false;
      }
      if (rev === rev && link.rev !== null && rev < link.rev) {
        return false;
      }
      link.rev = rev;
      onModel(state.model);
      return true;
    };

    link.start = function () {
      try {
        c4.subscribeToDataToUi(true);
      } catch (e) {
        log("subscribeToDataToUi failed", String(e));
      }
      hello();
    };

    return link;
  }

  // Rendering

  function text(v) {
    return typeof v === "string" && v !== "" ? v : DASH;
  }

  function esc(v) {
    return String(v).replace(/[&<>"]/g, function (c) {
      return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c];
    });
  }

  function iconUrl(name) {
    return ICON_ROOT + (/^[a-z0-9-]+$/.test(name || "") ? name : "cloudy") + ".svg";
  }

  function iconImg(name, cls) {
    return '<img class="' + cls + '" alt="" src="' + esc(iconUrl(name)) + '">';
  }

  var DROP =
    '<svg class="drop" viewBox="0 0 16 16" aria-hidden="true">' +
    '<path d="M8 1.5C6.3 4.8 3.4 7.6 3.4 10.4a4.6 4.6 0 0 0 9.2 0C12.6 7.6 9.7 4.8 8 1.5z"/></svg>';

  function arrow(to) {
    if (typeof to !== "number" || to !== to) {
      return "";
    }
    return (
      '<svg class="arrow" viewBox="0 0 16 16" aria-hidden="true" style="transform:rotate(' +
      Math.round(to) +
      'deg)"><path d="M8 1.5l4.8 12.5L8 11.2 3.2 14z"/></svg>'
    );
  }

  function cell(label, value) {
    return '<div class="cell"><div class="lbl">' + esc(label) + '</div><div class="val">' + esc(text(value)) + "</div></div>";
  }

  function sun(d) {
    var rise = text(d.sunrise);
    var set = text(d.sunset);
    return rise === DASH && set === DASH ? DASH : rise + " · " + set;
  }

  function renderDetails(d) {
    return (
      '<div class="sect">Readings</div><div class="cells">' +
      cell("Gusts", d.gusts) +
      cell("Dew point", d.dewPoint) +
      cell("UV", d.uv) +
      cell("Solar", d.solar) +
      cell("Brightness", d.brightness) +
      cell("Sun", sun(d)) +
      '</div><div class="sect">Rain</div><div class="cells">' +
      cell("Last hour", d.rainHour) +
      cell("Today", d.rainToday) +
      cell("Yesterday", d.rainYesterday) +
      cell("Rate", d.rainRate) +
      cell("Source", d.rainSource) +
      '</div><div class="sect">Lightning</div><div class="cells">' +
      cell("Last hour", d.strikesHour) +
      cell("Last 3 h", d.strikes3h) +
      cell("Last strike", d.lastStrike) +
      "</div>"
    );
  }

  function renderHours(hours) {
    var out = [];
    for (var i = 0; i < hours.length; i++) {
      var h = hours[i] || {};
      out.push(
        '<div class="hour">' +
          '<div class="hday">' +
          (h.day ? esc(h.day) : "&nbsp;") +
          "</div>" +
          '<div class="htime">' +
          esc(text(h.time)) +
          "</div>" +
          iconImg(h.icon, "hicon") +
          '<div class="htemp">' +
          esc(text(h.temp)) +
          "</div>" +
          '<div class="pct' +
          (h.dry ? " z" : "") +
          '">' +
          DROP +
          esc(text(h.rain)) +
          "</div></div>"
      );
    }
    return out.join("");
  }

  function pctOf(v, fallback) {
    var n = Number(v);
    return n === n ? Math.max(0, Math.min(100, n)) : fallback;
  }

  function renderDays(days) {
    var out = [];
    for (var i = 0; i < days.length; i++) {
      var d = days[i] || {};
      var from = pctOf(d.barFrom, 0);
      var to = Math.max(from, pctOf(d.barTo, 100));
      out.push(
        '<div class="day">' +
          '<div class="dname">' +
          esc(text(d.name)) +
          "</div>" +
          iconImg(d.icon, "dicon") +
          '<div class="pct">' +
          (d.rain ? esc(d.rain) : "") +
          "</div>" +
          '<div class="dlow">' +
          esc(text(d.low)) +
          "</div>" +
          '<div class="range"><i style="left:' +
          from +
          "%;right:" +
          (100 - to) +
          '%"></i></div>' +
          '<div class="dhigh">' +
          esc(text(d.high)) +
          "</div></div>"
      );
    }
    return out.join("");
  }

  function isEmptyModel(model) {
    var d = model.details;
    if (!d || typeof d !== "object") {
      return true;
    }
    for (var k in d) {
      if (Object.prototype.hasOwnProperty.call(d, k)) {
        return false;
      }
    }
    return true;
  }

  function byId(doc, id) {
    return doc.getElementById(id);
  }

  function setText(doc, id, value) {
    byId(doc, id).textContent = value;
  }

  function show(doc, id, on) {
    byId(doc, id).hidden = !on;
  }

  /** Puts a model on the page, and marks <html data-view> with what it showed ("page" or "waiting"). */
  function render(doc, model) {
    var body = doc.body;
    if (!model || typeof model !== "object" || isEmptyModel(model)) {
      body.className = "waiting";
      setText(doc, "wait-text", (model && model.banner) || "Waiting for the station");
      show(doc, "banner", false);
      doc.documentElement.setAttribute("data-view", "waiting");
      return;
    }
    var now = model.now || {};
    var wind = now.wind && typeof now.wind === "object" ? now.wind : {};
    var forecastOk = model.forecastOk === true;
    var banner = typeof model.banner === "string" ? model.banner : "";
    var nofcText = /^Forecast unavailable/.test(banner) ? banner : "Forecast unavailable";

    body.className = ((model.stationStale ? "stale " : "") + (forecastOk ? "" : "nofc")).trim();

    var icon = byId(doc, "now-icon");
    if (now.icon) {
      var url = iconUrl(now.icon);
      if (icon.getAttribute("src") !== url) {
        icon.setAttribute("src", url);
      }
      icon.hidden = false;
    } else {
      icon.hidden = true;
    }
    setText(doc, "now-temp", text(now.temp));
    setText(doc, "now-cond", typeof now.condition === "string" ? now.condition : "");
    var hl = text(now.high) === DASH && text(now.low) === DASH ? "" : " · H " + text(now.high) + " L " + text(now.low);
    setText(doc, "now-feels", "Feels " + text(now.feels) + hl);
    byId(doc, "now-wind").innerHTML =
      arrow(wind.to) + "<span>" + esc(text(wind.speed)) + " " + esc(wind.cardinal || "") + "</span>";
    setText(doc, "now-hum", text(now.humidity) + " humidity");
    setText(doc, "now-pres", text(now.pressure));
    byId(doc, "details").innerHTML = renderDetails(model.details);

    show(doc, "banner", banner !== "" && !(!forecastOk && banner === nofcText));
    setText(doc, "banner", banner);
    setText(doc, "nofc-text", nofcText);

    var hours = Array.isArray(model.hours) ? model.hours : [];
    var days = Array.isArray(model.days) ? model.days : [];
    byId(doc, "hours").innerHTML = forecastOk ? renderHours(hours) : "";
    byId(doc, "days").innerHTML = forecastOk ? renderDays(days) : "";
    var d = model.details;
    var sunLine = "";
    if (text(d.sunrise) !== DASH || text(d.sunset) !== DASH) {
      sunLine = "Sunrise " + text(d.sunrise) + " · Sunset " + text(d.sunset);
    }
    setText(doc, "sunline", sunLine);
    setText(doc, "attr", typeof model.attribution === "string" ? model.attribution : "Data: WeatherFlow Tempest");
    doc.documentElement.setAttribute("data-view", "page");
  }

  function setOpen(doc, open) {
    var tile = byId(doc, "now");
    tile.className = open ? "pn now open" : "pn now";
    tile.setAttribute("aria-expanded", open ? "true" : "false");
    setText(doc, "now-hint", open ? "Tap to close ⌃" : "Tap for all readings ⌄");
  }

  function boot(win) {
    var doc = win.document;
    var open = false;
    setOpen(doc, false);
    byId(doc, "now").addEventListener("click", function () {
      open = !open;
      setOpen(doc, open);
    });

    var link = createLink(
      win.C4 || { sendCommand: function () {}, subscribeToDataToUi: function () {} },
      function (model) {
        try {
          render(doc, model);
        } catch (e) {
          log("render failed", String(e));
        }
      },
      win
    );
    win.onDataToUi = function (response) {
      try {
        link.receive(response);
      } catch (e) {
        log("onDataToUi failed", String(e));
      }
    };
    win.onSendCommandError = function (message) {
      log("onSendCommandError", message);
    };
    win.onSubscribeToDataToUiError = function (message) {
      log("onSubscribeToDataToUiError", message);
    };
    if (!win.C4) {
      log("No C4 object: not running in Navigator");
    }
    link.start();
  }

  root.WxPage = {
    CMD: CMD,
    ASSET_ROOT: ASSET_ROOT,
    unwrap: unwrap,
    pageState: pageState,
    createLink: createLink,
    render: render,
  };

  if (root.document) {
    if (root.document.readyState === "loading") {
      root.document.addEventListener("DOMContentLoaded", function () {
        boot(root);
      });
    } else {
      boot(root);
    }
  }
})(this);
