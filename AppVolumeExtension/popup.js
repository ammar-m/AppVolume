let dragging = false;

function render() {
  if (dragging) return;
  chrome.runtime.sendMessage({ type: "get_state" }, (res) => {
    if (chrome.runtime.lastError || !res) return;

    const badge = document.getElementById("statusBadge");
    if (res.isConnected) {
      badge.textContent = "متصل بتطبيق الماك";
      badge.className = "badge connected";
    } else {
      badge.textContent = "وضع المتصفح";
      badge.className = "badge";
    }

    const container = document.getElementById("tabList");
    if (!res.tabs || res.tabs.length === 0) {
      container.innerHTML = '<div class="empty">لا يوجد تبويب يشغّل صوتاً حالياً.<br><span style="font-size:10px; color:#636366">شغّل فيديو في YouTube أو ادخل مكالمة Meet لتظهر هنا.</span></div>';
      return;
    }

    container.innerHTML = "";
    res.tabs.forEach((tab) => {
      const item = document.createElement("div");
      item.className = "tab-item";

      const effectiveVol = tab.isMuted ? 0 : tab.volume;
      const percent = Math.round(effectiveVol * 100);

      const favSrc = tab.favIconUrl || "icon48.png";

      item.innerHTML = `
        <div class="tab-header">
          <img class="tab-favicon" src="${favSrc}" onerror="this.src='icon48.png'" />
          <div class="tab-title" title="${tab.title}">${tab.title}</div>
          <div class="tab-percent">${percent}%</div>
        </div>
        <div class="tab-controls">
          <button class="mute-btn ${tab.isMuted ? 'muted' : ''}" data-tab="${tab.id}">
            ${tab.isMuted ? '🔇' : '🔊'}
          </button>
          <input type="range" dir="ltr" class="slider" min="0" max="1" step="0.01" value="${tab.volume}" data-tab="${tab.id}" ${tab.isMuted ? 'disabled' : ''} />
        </div>
      `;

      // Slider event
      const slider = item.querySelector(".slider");
      const percentEl = item.querySelector(".tab-percent");
      slider.addEventListener("pointerdown", () => { dragging = true; });
      slider.addEventListener("input", (e) => {
        const val = parseFloat(e.target.value);
        percentEl.textContent = Math.round(val * 100) + "%";
        chrome.runtime.sendMessage({ type: "set_volume", tabId: tab.id, volume: val });
      });
      slider.addEventListener("change", () => { dragging = false; render(); });
      slider.addEventListener("pointerup", () => { dragging = false; });

      // Mute button event
      const muteBtn = item.querySelector(".mute-btn");
      muteBtn.addEventListener("click", () => {
        chrome.runtime.sendMessage({ type: "toggle_mute", tabId: tab.id }, () => {
          render();
        });
      });

      container.appendChild(item);
    });
  });
}

document.addEventListener("DOMContentLoaded", () => {
  render();
  setInterval(render, 1500);
});
