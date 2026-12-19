const KEY = 'bardi_pqc_checklist';

function updateProgress() {
	const total =
		document.querySelectorAll('.step').length;

	const done =
		document.querySelectorAll('.step input:checked').length;

	document.getElementById('progress').textContent =
		`${done} / ${total} completed`;
}

function save() {
	const data = {};

	document.querySelectorAll('.step').forEach(step => {
		const cb = step.querySelector('input');

		data[step.dataset.id] = cb.checked;

		if (cb.checked) {
			step.classList.add('done');
		} else {
			step.classList.remove('done');
		}
	});

	localStorage.setItem(KEY, JSON.stringify(data));
	updateProgress();
}

const saved =
	JSON.parse(localStorage.getItem(KEY) || '{}');

document.querySelectorAll('.step').forEach(step => {
	const cb = step.querySelector('input');

	if (saved[step.dataset.id]) {
		cb.checked = true;
		step.classList.add('done');
	}

	cb.addEventListener('change', save);
});

document.querySelectorAll('.copy-btn').forEach(btn => {
	btn.addEventListener('click', async () => {
		const code =
			btn.parentElement.querySelector('code').innerText;

		try {
			await navigator.clipboard.writeText(code);

			btn.classList.add('copied');

			setTimeout(() => {
				btn.classList.remove('copied');
			}, 1500);
		} catch (err) {
			console.error(err);
		}
	});
});

updateProgress();
