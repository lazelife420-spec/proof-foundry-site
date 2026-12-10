// Cache Vault Founder checkout (Paddle Billing v2 overlay).
// OFF until christian's go-live OK: checkout is on HOLD and Paddle's domain review is not complete.
// To go live: set ENABLED = true, set TOKEN to the live client-side token (live_...).
// Never put the sandbox environment or a test token in production.
(function () {
  'use strict';
  var ENABLED = false;
  var TOKEN = '';
  var SUCCESS_URL = 'https://theprooffoundry.com/founders/?claimed=1';
  var buttons = document.querySelectorAll('[data-founder-checkout]');
  if (!ENABLED || !TOKEN || !buttons.length) return;
  var s = document.createElement('script');
  s.src = 'https://cdn.paddle.com/paddle/v2/paddle.js';
  s.onload = function () {
    if (!window.Paddle) return;
    window.Paddle.Initialize({ token: TOKEN });
    buttons.forEach(function (b) {
      var priceId = b.getAttribute('data-price-id') || 'pri_01m9bbjjkxwvngas99hqky8zxp';
      b.removeAttribute('disabled');
      b.removeAttribute('aria-disabled');
      b.addEventListener('click', function (e) {
        e.preventDefault();
        window.Paddle.Checkout.open({ items: [{ priceId: priceId, quantity: 1 }], settings: { successUrl: SUCCESS_URL } });
      });
    });
    document.querySelectorAll('[data-founder-checkout-status]').forEach(function (n) { n.textContent = ''; });
  };
  document.head.appendChild(s);
})();
