import { FormEvent, useEffect, useState } from 'react';
import { Item, ItemPriority, createItem, fetchItems, getGraphqlUrl } from './graphqlClient';

export function App() {
  const [items, setItems] = useState<Item[]>([]);
  const [loading, setLoading] = useState(true);
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const [title, setTitle] = useState('');
  const [description, setDescription] = useState('');
  const [priority, setPriority] = useState<ItemPriority>('MEDIUM');

  const loadItems = async () => {
    setLoading(true);
    setError(null);
    try {
      const data = await fetchItems();
      setItems(data);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Failed to load items');
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    void loadItems();
  }, []);

  const handleSubmit = async (e: FormEvent) => {
    e.preventDefault();
    const trimmed = title.trim();
    if (!trimmed) {
      setError('Title is required');
      return;
    }

    setSubmitting(true);
    setError(null);
    try {
      const created = await createItem({
        title: trimmed,
        description: description.trim(),
        priority,
      });
      setItems((prev) => [created, ...prev]);
      setTitle('');
      setDescription('');
      setPriority('MEDIUM');
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Failed to create item');
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <main className="container">
      <header className="header">
        <h1>Serverless GraphQL Items</h1>
        <p className="endpoint">Endpoint: {getGraphqlUrl()}</p>
      </header>

      <section className="card">
        <h2>Create Item</h2>
        <form onSubmit={handleSubmit} className="form">
          <label>
            Title
            <input
              type="text"
              value={title}
              onChange={(e) => setTitle(e.target.value)}
              placeholder="e.g. Configure RDS Proxy"
              required
            />
          </label>
          <label>
            Description
            <input
              type="text"
              value={description}
              onChange={(e) => setDescription(e.target.value)}
              placeholder="Optional details"
            />
          </label>
          <label>
            Priority
            <select
              value={priority}
              onChange={(e) => setPriority(e.target.value as ItemPriority)}
            >
              <option value="LOW">LOW</option>
              <option value="MEDIUM">MEDIUM</option>
              <option value="HIGH">HIGH</option>
            </select>
          </label>
          <button type="submit" disabled={submitting}>
            {submitting ? 'Creating...' : 'Create Item'}
          </button>
        </form>
      </section>

      {error && (
        <p role="alert" className="error">
          {error}
        </p>
      )}

      <section className="card">
        <div className="list-header">
          <h2>Items ({items.length})</h2>
          <button type="button" onClick={() => void loadItems()} disabled={loading}>
            Refresh
          </button>
        </div>

        {loading ? (
          <p>Loading items...</p>
        ) : items.length === 0 ? (
          <p>No items found.</p>
        ) : (
          <ul className="item-list">
            {items.map((item) => (
              <li key={item.id} className="item-row">
                <div>
                  <strong>{item.title}</strong>
                  {item.description && <p className="desc">{item.description}</p>}
                </div>
                <div className="badges">
                  <span className="badge">{item.status}</span>
                  <span className="badge">{item.priority}</span>
                </div>
              </li>
            ))}
          </ul>
        )}
      </section>
    </main>
  );
}

export default App;
