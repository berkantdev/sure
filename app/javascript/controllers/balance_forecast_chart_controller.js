import { Controller } from "@hotwired/stimulus";
import * as d3 from "d3";
import {
  CHART_TOOLTIP_CONTEXT_CLASSES,
  CHART_TOOLTIP_VALUE_CLASSES,
  createChartTooltip,
} from "utils/chart_tooltip";

// A cash account's balance forecast (Account::BalanceForecast).
//
//   past      the recorded balance over the last weeks. Solid: fact.
//   forecast  where the balance is heading, day by day. Dashed: an estimate.
//   band      the range a month like the past ones could land in, widening
//             with the days ahead.
//
// Below zero the forecast turns destructive, through a clip at the zero line,
// so the days in the red read as such without a legend. The low point is
// marked and labelled. Recorded and forecast differ by dash pattern as well
// as by colour, so the chart reads in greyscale too.
//
// Money and dates are formatted in the request's locale, which travels in the
// payload: the layout hard-codes lang="en".

// Date-only strings parse as UTC midnight in `new Date`, shifting the day
// back for anyone west of Greenwich. Parse the components instead.
const parseDate = (s) => {
  if (!s) return null;
  const [y, m, d] = s.split("-").map(Number);
  return new Date(y, m - 1, d);
};

let clipSerial = 0;

export default class extends Controller {
  static values = { data: Object };

  connect() {
    this._draw = this._draw.bind(this);
    // A window resize also resizes the element, so both observers fire for
    // one event. Coalesce them into one redraw per animation frame.
    this._scheduleDraw = () => {
      if (this._frame) return;
      this._frame = requestAnimationFrame(() => {
        this._frame = null;
        this._draw();
      });
    };
    window.addEventListener("resize", this._scheduleDraw);
    if (typeof ResizeObserver !== "undefined") {
      this._observer = new ResizeObserver(this._scheduleDraw);
      this._observer.observe(this.element);
    } else {
      this._draw();
    }
  }

  disconnect() {
    window.removeEventListener("resize", this._scheduleDraw);
    if (this._frame) cancelAnimationFrame(this._frame);
    this._frame = null;
    this._observer?.disconnect();
    this._tooltip?.remove();
  }

  _draw() {
    const root = this.element;
    const width = root.clientWidth;
    const height = root.clientHeight;
    if (width <= 0 || height <= 0) return;

    root.innerHTML = "";
    const data = this.dataValue || {};
    const toPoint = (p) => ({ ...p, date: parseDate(p.date) });
    const past = (data.past || []).map(toPoint);
    const forecast = (data.forecast || []).map(toPoint);
    if (forecast.length < 2) return;

    const today = parseDate(data.today);
    // The recorded line runs into today's forecast point, so the two meet.
    const recorded = past.length ? [...past, forecast[0]] : [];

    // Functional tokens, applied with .style(): a CSS variable is not
    // substituted in an SVG presentation attribute.
    const primary = "var(--color-info)";
    const negative = "var(--color-destructive)";
    const muted = "currentColor";

    const margin = { top: 16, right: 16, bottom: 24, left: 52 };
    const start = recorded.length ? recorded[0].date : forecast[0].date;
    const end = forecast.at(-1).date;
    const x = d3
      .scaleTime()
      .domain([start, end])
      .range([margin.left, width - margin.right]);

    const values = [
      ...recorded.map((p) => p.balance),
      ...forecast.flatMap((p) => [p.low, p.high]),
      0,
    ];
    const [minValue, maxValue] = d3.extent(values);
    const pad = (maxValue - minValue || 1) * 0.08;
    const y = d3
      .scaleLinear()
      .domain([minValue - pad, maxValue + pad])
      .nice()
      .range([height - margin.bottom, margin.top]);

    const svg = d3
      .select(root)
      .append("svg")
      .attr("width", width)
      .attr("height", height)
      .attr("role", "img")
      .attr("aria-label", data.aria_description || "")
      .attr(
        "aria-roledescription",
        data.labels?.interactive_chart || "interactive chart",
      )
      .attr("aria-keyshortcuts", "ArrowLeft ArrowRight Home End Escape");

    const id = `${root.id || `balance-forecast-${++clipSerial}`}-clip`;
    const defs = svg.append("defs");
    const plotWidth = Math.max(0, width - margin.left - margin.right);
    const plotHeight = Math.max(0, height - margin.top - margin.bottom);
    const zeroY = Math.min(Math.max(y(0), margin.top), height - margin.bottom);
    const clip = (suffix, top, bottom) =>
      defs
        .append("clipPath")
        .attr("id", `${id}-${suffix}`)
        .append("rect")
        .attr("x", margin.left)
        .attr("y", top)
        .attr("width", plotWidth)
        .attr("height", Math.max(0, bottom - top));
    clip("plot", margin.top, height - margin.bottom);
    clip("above", margin.top, zeroY);
    clip("below", zeroY, height - margin.bottom);

    // Axes first, so everything draws over them. Text in currentColor: the
    // container carries the text token, so the axis follows the theme.
    const locale = data.locale || undefined;
    const dayFormat = new Intl.DateTimeFormat(locale, {
      day: "numeric",
      month: "short",
    });
    const moneyFormat = (() => {
      try {
        return new Intl.NumberFormat(locale, {
          style: "currency",
          currency: data.currency || "USD",
          maximumFractionDigits: 0,
        });
      } catch {
        return new Intl.NumberFormat(locale, { maximumFractionDigits: 0 });
      }
    })();
    const money = (value) => moneyFormat.format(value);
    const compact = new Intl.NumberFormat(locale, { notation: "compact" });

    const styleAxis = (g) => {
      g.selectAll("text")
        .style("fill", "currentColor")
        .style("opacity", 0.7)
        .style("font-size", "11px");
      g.selectAll("line,path")
        .style("stroke", "currentColor")
        .style("opacity", 0.15);
    };
    svg
      .append("g")
      .attr("transform", `translate(0,${height - margin.bottom})`)
      .call(
        d3
          .axisBottom(x)
          .ticks(Math.max(2, Math.floor(width / 110)))
          .tickFormat((d) => dayFormat.format(d))
          .tickSizeOuter(0),
      )
      .call(styleAxis);
    svg
      .append("g")
      .attr("transform", `translate(${margin.left},0)`)
      .call(
        d3
          .axisLeft(y)
          .ticks(5)
          .tickSize(-plotWidth)
          .tickFormat((d) => compact.format(d)),
      )
      .call(styleAxis)
      .call((g) => g.select(".domain").remove());

    // The band, under every line.
    const band = d3
      .area()
      .x((d) => x(d.date))
      .y0((d) => y(d.low))
      .y1((d) => y(d.high))
      .curve(d3.curveMonotoneX);
    svg
      .append("path")
      .datum(forecast)
      .attr("d", band)
      .attr("clip-path", `url(#${id}-plot)`)
      .attr("data-series", "band")
      .style("fill", primary)
      .style("fill-opacity", 0.1);

    // The zero line, when the axis reaches it.
    if (y.domain()[0] < 0) {
      svg
        .append("line")
        .attr("x1", margin.left)
        .attr("x2", width - margin.right)
        .attr("y1", y(0))
        .attr("y2", y(0))
        .attr("data-zero-line", "")
        .style("stroke", negative)
        .style("stroke-width", 1)
        .style("opacity", 0.5);
    }

    const line = d3
      .line()
      .x((d) => x(d.date))
      .y((d) => y(d.balance))
      .curve(d3.curveMonotoneX);
    const drawLine = (points, { color, dash, clipId, key }) =>
      svg
        .append("path")
        .datum(points)
        .attr("d", line)
        .attr("clip-path", `url(#${id}-${clipId})`)
        .attr("data-series", key)
        .style("fill", "none")
        .style("stroke", color)
        .style("stroke-width", 2)
        .style("stroke-linecap", "round")
        .style("stroke-linejoin", "round")
        .style("stroke-dasharray", dash || "none");

    if (recorded.length > 1) {
      drawLine(recorded, { color: primary, clipId: "above", key: "past" });
      drawLine(recorded, {
        color: negative,
        clipId: "below",
        key: "past-negative",
      });
    }
    drawLine(forecast, {
      color: primary,
      dash: "5 4",
      clipId: "above",
      key: "forecast",
    });
    drawLine(forecast, {
      color: negative,
      dash: "5 4",
      clipId: "below",
      key: "forecast-negative",
    });

    // Today.
    if (today) {
      svg
        .append("line")
        .attr("x1", x(today))
        .attr("x2", x(today))
        .attr("y1", margin.top)
        .attr("y2", height - margin.bottom)
        .style("stroke", muted)
        .style("stroke-dasharray", "2 3")
        .style("opacity", 0.35);
      svg
        .append("text")
        .attr("x", x(today) + 4)
        .attr("y", margin.top + 10)
        .text(data.labels?.today || "")
        .style("fill", "currentColor")
        .style("opacity", 0.6)
        .style("font-size", "11px");
    }

    // Days with a known event, as dots on the forecast line.
    const eventDates = new Set(
      (data.events || []).map((e) => parseDate(e.date).getTime()),
    );
    svg
      .append("g")
      .selectAll("circle")
      .data(forecast.filter((p) => eventDates.has(p.date.getTime())))
      .join("circle")
      .attr("cx", (d) => x(d.date))
      .attr("cy", (d) => y(d.balance))
      .attr("r", 3)
      .style("fill", (d) => (d.balance < 0 ? negative : primary));

    // The low point, marked and labelled; the label flips to the left of the
    // marker near the right edge so it stays inside the chart.
    const low = data.low_point && toPoint(data.low_point);
    if (low) {
      const lx = x(low.date);
      const ly = y(low.balance);
      const color = low.balance < 0 ? negative : primary;
      svg
        .append("circle")
        .attr("cx", lx)
        .attr("cy", ly)
        .attr("r", 5)
        .attr("data-low-point", "")
        .style("fill", "var(--color-container)")
        .style("stroke", color)
        .style("stroke-width", 2);
      const nearRight = lx > width - margin.right - 140;
      svg
        .append("text")
        .attr("x", nearRight ? lx - 9 : lx + 9)
        .attr("y", Math.min(ly + 16, height - margin.bottom - 4))
        .attr("text-anchor", nearRight ? "end" : "start")
        .text(`${data.labels?.low_point || ""} ${money(low.balance)}`)
        .style("fill", color)
        .style("font-size", "11px")
        .style("font-weight", 500);
    }

    this._installInteraction(svg, {
      x,
      width,
      height,
      margin,
      data,
      recorded,
      forecast,
      money,
    });
  }

  _installInteraction(
    svg,
    { x, width, height, margin, data, recorded, forecast, money },
  ) {
    this._tooltip?.remove();
    this.element.style.position = "relative";
    const tooltip = createChartTooltip(this.element);
    this._tooltip = tooltip;

    const locale = data.locale || undefined;
    const dateFormat = new Intl.DateTimeFormat(locale, {
      weekday: "short",
      day: "numeric",
      month: "short",
    });
    const eventsByDay = d3.group(data.events || [], (e) => e.date);
    const isoDay = (date) =>
      `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, "0")}-${String(date.getDate()).padStart(2, "0")}`;

    // Every day on the chart, recorded first, the forecast after (today is in
    // both; the forecast's copy wins, as it carries the band).
    const stops = [
      ...recorded.slice(0, -1).map((p) => ({ ...p, kind: "past" })),
      ...forecast.map((p) => ({ ...p, kind: "forecast" })),
    ];
    const bisect = d3.bisector((d) => d.date).left;
    const nearest = (date) => {
      const i = bisect(stops, date);
      const a = stops[Math.max(0, i - 1)];
      const b = stops[Math.min(stops.length - 1, i)];
      return date - a.date <= b.date - date ? a : b;
    };

    const marker = svg
      .append("line")
      .attr("y1", margin.top)
      .attr("y2", height - margin.bottom)
      .style("stroke", "currentColor")
      .style("opacity", 0)
      .style("pointer-events", "none");

    const row = (text, classes) => {
      const div = document.createElement("div");
      if (classes) div.className = classes;
      div.textContent = text;
      return div;
    };

    const showAt = (point) => {
      const label =
        point.kind === "past"
          ? data.labels?.recorded || ""
          : data.labels?.forecast || "";
      const valueRow = document.createElement("div");
      const value = document.createElement("span");
      value.className = CHART_TOOLTIP_VALUE_CLASSES;
      value.textContent = money(point.balance);
      valueRow.append(`${label}: `, value);
      const rows = [
        row(dateFormat.format(point.date), CHART_TOOLTIP_CONTEXT_CLASSES),
        valueRow,
      ];
      if (point.kind === "forecast" && point.high !== point.low) {
        rows.push(
          row(
            `${data.labels?.range || ""}: ${money(point.low)} – ${money(point.high)}`,
            CHART_TOOLTIP_CONTEXT_CLASSES,
          ),
        );
      }
      for (const event of eventsByDay.get(isoDay(point.date)) || []) {
        rows.push(row(`${event.name}: ${money(event.amount)}`, "text-xs"));
      }
      tooltip.replaceChildren(...rows);
      tooltip.style.display = "block";
      const px = x(point.date);
      const left = Math.min(px + 12, width - tooltip.offsetWidth - 4);
      tooltip.style.left = `${Math.max(margin.left, left)}px`;
      tooltip.style.top = `${margin.top}px`;
      marker.attr("x1", px).attr("x2", px).style("opacity", 0.3);
    };

    const announce = (on) => {
      if (on) {
        tooltip.setAttribute("role", "status");
        tooltip.setAttribute("aria-live", "polite");
      } else {
        tooltip.removeAttribute("role");
        tooltip.removeAttribute("aria-live");
      }
    };
    const hide = () => {
      tooltip.style.display = "none";
      announce(false);
      marker.style("opacity", 0);
    };

    svg
      .append("rect")
      .attr("x", margin.left)
      .attr("y", margin.top)
      .attr("width", Math.max(0, width - margin.left - margin.right))
      .attr("height", Math.max(0, height - margin.top - margin.bottom))
      .style("fill", "transparent")
      .style("cursor", "crosshair")
      .on("pointermove", (event) => {
        announce(false);
        const [px] = d3.pointer(event);
        showAt(nearest(x.invert(px)));
      })
      .on("pointerleave", hide);

    // Keyboard: the arrow keys step through the days, starting at today.
    svg.attr("tabindex", 0);
    const todayIndex = Math.max(0, recorded.length - 1);
    let focused = null;
    svg.on("keydown", (event) => {
      if (
        !["ArrowLeft", "ArrowRight", "Home", "End", "Escape"].includes(
          event.key,
        )
      )
        return;
      event.preventDefault();
      if (event.key === "Escape") {
        focused = null;
        hide();
        return;
      }
      if (focused === null) focused = todayIndex;
      else if (event.key === "ArrowLeft") focused = Math.max(0, focused - 1);
      else if (event.key === "ArrowRight")
        focused = Math.min(stops.length - 1, focused + 1);
      else if (event.key === "Home") focused = 0;
      else focused = stops.length - 1;
      announce(true);
      showAt(stops.at(focused));
    });
    svg.on("blur", () => {
      focused = null;
      hide();
    });
  }
}
