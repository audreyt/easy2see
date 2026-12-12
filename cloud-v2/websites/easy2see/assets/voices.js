const root = document.documentElement
const key = 'easy2see-lang'
const url = new URL(location.href)
const requested = url.searchParams.get('lang')
let preferred
try {
  preferred = localStorage.getItem(key)
} catch {}
if (preferred !== 'en' && preferred !== 'zh') preferred = undefined
const languages = (Array.isArray(navigator.languages) && navigator.languages.length ? navigator.languages : [navigator.language || 'en'])
const primary = languages.find(lang => /^(zh|en)\b/i.test(lang)) || 'en'
const title = document.title
const description = document.querySelector('meta[name="description"]')
const english = description.content
const options = document.querySelectorAll('.lang-option')
function show(language) {
  language = language === 'zh' ? 'zh' : 'en'
  const zh = language === 'zh'
  root.lang = zh ? 'zh-TW' : 'en'
  root.dataset.lang = language
  document.title = zh ? document.querySelector('title').dataset.zh : title
  description.content = zh ? description.dataset.zh : english
  for (const button of options) button.setAttribute('aria-pressed', String(button.dataset.lang === language))
  try {
    localStorage.setItem(key, language)
  } catch {}
}
show(['en', 'zh'].includes(requested) ? requested : preferred || primary.slice(0, 2).toLowerCase())
for (const button of options) button.addEventListener('click', () => show(button.dataset.lang))
if (requested) {
  url.searchParams.delete('lang')
  history.replaceState(null, '', url)
}
