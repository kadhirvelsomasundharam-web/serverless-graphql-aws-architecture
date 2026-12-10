import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { App } from '../src/App';

describe('App', () => {
  afterEach(() => {
    vi.restoreAllMocks();
  });

  it('loads items on mount and creates a new item via GraphQL', async () => {
    const fetchMock = vi
      .fn()
      .mockResolvedValueOnce({
        ok: true,
        json: async () => ({
          data: {
            items: [
              {
                id: '1',
                title: 'Existing Task',
                description: 'Loaded from API',
                status: 'TODO',
                priority: 'HIGH',
                createdAt: '2026-01-01T00:00:00.000Z',
              },
            ],
          },
        }),
      })
      .mockResolvedValueOnce({
        ok: true,
        json: async () => ({
          data: {
            createItem: {
              id: '2',
              title: 'New GraphQL Task',
              description: 'Created from form',
              status: 'TODO',
              priority: 'MEDIUM',
              createdAt: '2026-01-01T00:01:00.000Z',
            },
          },
        }),
      });

    vi.stubGlobal('fetch', fetchMock);

    render(<App />);

    expect(await screen.findByText('Existing Task')).toBeInTheDocument();

    fireEvent.change(screen.getByLabelText(/title/i), {
      target: { value: 'New GraphQL Task' },
    });
    fireEvent.change(screen.getByLabelText(/description/i), {
      target: { value: 'Created from form' },
    });
    fireEvent.click(screen.getByRole('button', { name: /create item/i }));

    await waitFor(() => {
      expect(screen.getByText('New GraphQL Task')).toBeInTheDocument();
    });
    expect(fetchMock).toHaveBeenCalledTimes(2);
  });
});
