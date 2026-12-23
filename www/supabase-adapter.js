(function () {
  const URL = 'https://aqermvbzsbhmcliiiihp.supabase.co';
  const KEY = 'sb_publishable_f9FPt68n-ydFw6uIVSgwzw_dHXX8d2o';
  const client = window.supabase.createClient(URL, KEY);
  // Supabase emits this only after it has validated a password-recovery link.
  // Keep recovery handling in the app instead of treating the link as a normal sign-in.
  client.auth.onAuthStateChange((event) => {
    if (event === 'PASSWORD_RECOVERY') {
      window.svaraRecoveryMode = true;
      if (location.hash !== '#reset') {
        history.replaceState(null, '', location.pathname + location.search + '#reset');
        window.dispatchEvent(new HashChangeEvent('hashchange'));
      }
    }
  });

  const mapSettings = row => row ? ({
    ...row,
    name: row.business_name,
    upi: row.upi_id || '',
    returns: row.return_policy || '',
    logoId: row.logo_url || ''
  }) : null;

  const mapProduct = row => {
    const media = {};
    for (const image of row.product_images || []) {
      const key = image.view_name || 'flat';
      if (!media[key]) media[key] = { id: image.image_url };
    }
    return {
      ...row,
      id: row.id,
      code: row.code,
      name: row.name,
      cat: row.category || '',
      fabric: row.fabric || '',
      colour: row.colour || '',
      desc: row.description || '',
      resell: Number(row.reseller_price || 0),
      whole: Number(row.wholesale_price || 0),
      moq: Number(row.wholesale_min_qty || 1),
      cost: Number(row.reference_cost || 0),
      resellMarginPct: Number(row.reseller_margin_pct || 15),
      wholeMarginPct: Number(row.wholesale_margin_pct || 8),
      catalogueStatus: row.catalogue_status || (row.active === false ? 'archived' : 'published'),
      createdBy: row.created_by || '',
      reviewNote: row.review_note || '',
      reviewedAt: row.reviewed_at ? new Date(row.reviewed_at).getTime() : null,
      inStock: row.in_stock === true,
      forResell: row.active !== false,
      forWholesale: row.active !== false,
      media
    };
  };

  const mapStock = row => ({
    ...row,
    id: row.id,
    pid: row.product_id,
    loc: row.location_name,
    onHand: Number(row.quantity || 0),
    reserved: Number(row.reserved_quantity || 0),
    sold: 0,
    damaged: 0,
    received: Number(row.quantity || 0)
  });

  const mapOrder = row => {
    const items = (row.order_items || []).map(i => ({
      pid: i.product_id, code: i.product_code, name: i.product_name,
      qty: Number(i.quantity || 0), unit: Number(i.unit_price || 0),
      sell: Number(i.reseller_selling_price || 0)
    }));
    return {
      ...row,
      id: row.id,
      no: row.order_number,
      mode: row.mode,
      createdAt: row.created_at ? new Date(row.created_at).getTime() : Date.now(),
      status: row.status || 'new',
      by: row.created_by ? { id: row.created_by } : {},
      cust: { name: row.customer_name, phone: row.customer_phone, l1: row.customer_address, city: row.customer_city, state: row.customer_state, pin: row.customer_pincode },
      items,
      notes: row.notes || '',
      pay: { entries: row.payment_status && row.payment_status !== 'pending' ? [{ st: row.payment_status }] : [] }
    };
  };

  const tableQuery = async (table, state) => {
    // The safe catalogue RPC returns role-appropriate prices and availability.
    // A short compatibility fallback keeps the app usable until its SQL migration is run.
    if (table === 'products') {
      const result = await client.rpc('svara_catalogue');
      if (!result.error) {
        let rows = Array.isArray(result.data) ? result.data : (result.data || []);
        for (const w of state.where || []) rows = rows.filter(row => row[w.field] === w.value);
        if (state.order) rows = rows.slice().sort((a, b) => String(a[state.order.field] || '').localeCompare(String(b[state.order.field] || '')) * (state.order.dir === 'desc' ? -1 : 1));
        if (state.limit) rows = rows.slice(0, state.limit);
        return { data: rows, error: null };
      }
      if (result.error.code !== 'PGRST202') return result;
    }
    let query = table === 'products'
      ? client.from('products').select('*, product_images(*)')
      : table === 'orders'
      ? client.from('orders').select('*, order_items(*)')
      : client.from(table).select('*');
    for (const w of state.where || []) query = query.eq(w.field, w.value);
    if (state.order) query = query.order(state.order.field, { ascending: state.order.dir !== 'desc' });
    if (state.limit) query = query.limit(state.limit);
    return query;
  };

  const wrapCollection = (name, state = {}) => ({
    where(field, op, value) {
      const next = { ...state, where: [...(state.where || []), { field, value: op === '==' ? value : value }] };
      return wrapCollection(name, next);
    },
    orderBy(field, dir = 'asc') { return wrapCollection(name, { ...state, order: { field, dir } }); },
    limit(n) { return wrapCollection(name, { ...state, limit: n }); },
    async get() {
      const { data, error } = await tableQuery(name, state);
      if (error) throw error;
      const rows = (data || []).map(row => ({ id: row.id, data: () => name === 'products' ? mapProduct(row) : name === 'stock' ? mapStock(row) : name === 'orders' ? mapOrder(row) : row }));
      return { docs: rows };
    },
    onSnapshot(callback, onError) {
      let alive = true;
      const load = async () => {
        try { const snap = await wrapCollection(name, state).get(); if (alive) callback({ docs: snap.docs, metadata: { fromCache: false } }); }
        catch (e) { if (alive && onError) onError(e); }
      };
      load();
      const channel = client.channel('svara-' + name + '-' + Math.random().toString(36).slice(2))
        .on('postgres_changes', { event: '*', schema: 'public', table: name }, load)
        .subscribe();
      return () => { alive = false; client.removeChannel(channel); };
    }
  });

  const doc = path => {
    const [table, id] = path.split('/');
    return {
      async get() {
        if (table === 'settings' && id === 'business') {
          const { data, error } = await client.from('business_settings').select('*').eq('id', true).maybeSingle();
          if (error) throw error;
          return { exists: !!data, data: () => mapSettings(data) };
        }
        const select = table === 'orders' ? '*, order_items(*)' : '*';
        const { data, error } = await client.from(table).select(select).eq('id', id).maybeSingle();
        if (error) throw error;
        return { exists: !!data, data: () => table === 'orders' ? mapOrder(data) : data };
      },
      async set(value) {
        if (table === 'settings' && id === 'business') {
          const row = { id: true, business_name: value.name || 'Svara Reselling', phone: value.phone || null, whatsapp: value.whatsapp || null, upi_id: value.upi || null, address: value.address || null, return_policy: value.returns || 'No returns', logo_url: value.logoId || null, updated_at: new Date().toISOString() };
          const { error } = await client.from('business_settings').upsert(row); if (error) throw error; return;
        }
        if (table === 'products') {
          const { data: authData } = await client.auth.getUser();
          const actorId = authData?.user?.id || null;
          const isNewProduct = !(id && id !== 'new' && id.startsWith && id.length === 36);
          if (!actorId) throw new Error('Please sign in before saving a product.');
          const row = {
            ...(id && id !== 'new' && id.startsWith && id.length === 36 ? { id } : {}),
            ...(isNewProduct ? { created_by: actorId } : {}),
            code: value.code,
            name: value.name,
            category: value.cat || null,
            fabric: value.fabric || null,
            colour: value.colour || null,
            description: value.desc || null,
            reseller_price: Number(value.resell || 0),
            wholesale_price: Number(value.whole || 0),
            wholesale_min_qty: Number(value.moq || 1),
            reference_cost: Number(value.cost || 0),
            reseller_margin_pct: Number(value.resellMarginPct || 0),
            wholesale_margin_pct: Number(value.wholeMarginPct || 0),
            catalogue_status: value.catalogueStatus || (value.active !== false ? 'published' : 'draft'),
            active: value.active === true,
            updated_at: new Date().toISOString()
          };
          const { data, error } = await client.from('products').upsert(row).select('id').single();
          if (error) throw error;
          if (value.media) {
            await client.from('product_images').delete().eq('product_id', data.id);
            const images = Object.entries(value.media).filter(([, m]) => m?.id).map(([view_name, m], sort_order) => ({ product_id: data.id, image_url: m.id, view_name, sort_order }));
            if (images.length) { const result = await client.from('product_images').insert(images); if (result.error) throw result.error; }
          }
          return data;
        }
        if (table === 'stock') {
          const row = {
            ...(id && id.length === 36 ? { id } : {}),
            product_id: value.pid,
            location_name: value.loc || 'Main stock',
            quantity: Number(value.onHand || 0),
            reserved_quantity: Number(value.reserved || 0),
            updated_at: new Date().toISOString()
          };
          const { data, error } = await client.from('stock').upsert(row, { onConflict: 'product_id,location_name' }).select('id').single();
          if (error) throw error;
          return data;
        }
        if (table === 'orders') {
          const { data: authData } = await client.auth.getUser();
          const actorId = authData?.user?.id || null;
          if (!actorId) throw new Error('Please sign in before placing an order.');
          const isExistingOrder = id && id.length === 36;
          const orderRow = {
            ...(isExistingOrder ? { id } : { created_by: actorId }),
            order_number: value.no,
            mode: value.mode === 'wholesale' ? 'wholesale' : 'resell',
            customer_name: value.cust?.name || 'Customer',
            customer_phone: value.cust?.phone || '0000000000',
            customer_address: [value.cust?.l1, value.cust?.l2].filter(Boolean).join(', ') || null,
            customer_city: value.cust?.city || null,
            customer_state: value.cust?.state || null,
            customer_pincode: value.cust?.pin || null,
            status: value.status || 'new',
            payment_status: value.pay?.entries?.some(e => e.st === 'verified') ? 'verified' : 'pending',
            total_amount: Number(value.total_amount || (value.items || []).reduce((sum, i) => sum + Number(i.unit || 0) * Number(i.qty || 0), 0)),
            notes: value.notes || null,
            updated_at: new Date().toISOString()
          };
          const { data, error } = await client.from('orders').upsert(orderRow, { onConflict: 'order_number' }).select('id').single();
          if (error) throw error;
          if (Array.isArray(value.items)) {
            await client.from('order_items').delete().eq('order_id', data.id);
            const items = value.items.map(i => ({ order_id: data.id, product_id: i.pid, product_code: i.code || '', product_name: i.name || '', quantity: Number(i.qty || 1), unit_price: Number(i.unit || 0), reseller_selling_price: Number(i.sell || 0) }));
            if (items.length) { const result = await client.from('order_items').insert(items); if (result.error) throw result.error; }
          }
          return data;
        }
        throw new Error('This Supabase write path is not migrated yet: ' + path);
      },
      async update(value) { return this.set(value); }
      ,onSnapshot(callback, onError) {
        let alive = true;
        const load = async () => {
          try { const snap = await this.get(); if (alive) callback(snap); }
          catch (e) { if (alive && onError) onError(e); }
        };
        load();
        const channel = client.channel('svara-settings-' + Math.random().toString(36).slice(2))
          .on('postgres_changes', { event: '*', schema: 'public', table: 'business_settings' }, load)
          .subscribe();
        return () => { alive = false; client.removeChannel(channel); };
      }
    };
  };

  const authUser = {
    async session() { const { data } = await client.auth.getSession(); return data.session; },
    async id() { return (await this.session())?.user?.id || null; },
    async profile() { const id = await this.id(); if (!id) return null; const { data } = await client.from('user_profiles').select('*').eq('id', id).maybeSingle(); return data; },
    async isOwner() { return (await this.profile())?.role === 'owner'; },
    async canEdit() { const p = await this.profile(); return !!p?.active && ['owner','team'].includes(p.role); },
    async can(permission) { return this.canEdit(); },
    async profiles(ids) { const { data } = await client.from('user_profiles').select('id,full_name').in('id', ids); return Object.fromEntries((data || []).map(p => [p.id, { name: p.full_name }])); },
    async signIn(email, password) {
      const { error } = await client.auth.signInWithPassword({ email, password });
      if (error) throw error;
      // The database binds only partner accounts. Owner and teammate accounts can
      // use multiple devices, while partner accounts are locked server-side.
      let deviceId = localStorage.getItem('svara_device_id');
      if (!deviceId) { deviceId = crypto.randomUUID(); localStorage.setItem('svara_device_id', deviceId); }
      const result = await client.rpc('bind_svara_partner_device', { p_device_id: deviceId });
      if (result.error) { await client.auth.signOut(); throw result.error; }
    },
    async signUp(email, password, name, partnerType) { const { data, error } = await client.auth.signUp({ email, password, options: { data: { full_name: name, partner_type: partnerType === 'wholesale' ? 'wholesale' : 'reseller' } } }); if (error) throw error; return data.user?.id || null; },
    // The recovery token is issued and verified by Supabase; never by the browser.
    async resetPassword(email) { const { error } = await client.auth.resetPasswordForEmail(email, { redirectTo: 'https://svonlinework-dot.github.io/svara-reselling/www/' }); if (error) throw error; },
    async updatePassword(password) { const { error } = await client.auth.updateUser({ password }); if (error) throw error; },
    async signOut() { await client.auth.signOut(); }
    ,async wishlist() {
      const id = await this.id(); if (!id) return [];
      const { data, error } = await client.from('product_wishlists').select('product_id').eq('user_id', id);
      if (error) throw error;
      return (data || []).map(row => row.product_id);
    }
    ,async toggleWishlist(productId, shouldSave) {
      const id = await this.id(); if (!id) throw new Error('Please sign in first.');
      const query = client.from('product_wishlists');
      const result = shouldSave
        ? await query.upsert({ user_id: id, product_id: productId }, { onConflict: 'user_id,product_id' })
        : await query.delete().eq('user_id', id).eq('product_id', productId);
      if (result.error) throw result.error;
    }
    ,async partnerApplications() {
      const profile = await this.profile();
      if (profile?.role !== 'owner') return [];
      const { data, error } = await client.from('user_profiles')
        .select('id,full_name,phone,partner_type,approval_status,requested_at')
        .eq('role', 'partner').order('requested_at', { ascending: false });
      if (error) throw error;
      return data || [];
    }
    ,async reviewPartner(userId, decision, partnerType) {
      const { error } = await client.rpc('review_svara_partner', {
        p_user_id: userId, p_decision: decision, p_partner_type: partnerType
      });
      if (error) throw error;
    }
    ,async reviewProduct(productId, decision, note = '') {
      const { error } = await client.rpc('review_svara_product', {
        p_product_id: productId, p_decision: decision, p_note: note || null
      });
      if (error) throw error;
    }
    ,async operations() {
      const profile = await this.profile();
      if (!profile || !['owner', 'team'].includes(profile.role) || !profile.active) return { tasks: [], proofs: [] };
      const [tasksResult, proofsResult, teamResult, communicationsResult] = await Promise.all([
        client.from('order_tasks').select('*').order('updated_at', { ascending: false }),
        client.from('order_payment_proofs').select('*').order('created_at', { ascending: false }),
        client.rpc('svara_team_directory'),
        client.from('order_communications').select('*').order('created_at', { ascending: false })
      ]);
      if (tasksResult.error) throw tasksResult.error;
      if (proofsResult.error) throw proofsResult.error;
      if (teamResult.error) throw teamResult.error;
      if (communicationsResult.error) throw communicationsResult.error;
      return {
        tasks: (tasksResult.data || []).map(row => ({ ...row, orderId: row.order_id, assignedTo: row.assigned_to || '', createdBy: row.created_by, createdAt: new Date(row.created_at).getTime(), updatedAt: new Date(row.updated_at).getTime() })),
        proofs: (proofsResult.data || []).map(row => ({ ...row, orderId: row.order_id, submittedBy: row.submitted_by, reviewedBy: row.reviewed_by || '', createdAt: new Date(row.created_at).getTime() })),
        team: teamResult.data || [],
        communications: (communicationsResult.data || []).map(row => ({ ...row, orderId: row.order_id, createdBy: row.created_by, createdAt: new Date(row.created_at).getTime() }))
      };
    }
    ,async createTask(value) {
      const id = await this.id(); if (!id) throw new Error('Please sign in first.');
      const { error } = await client.from('order_tasks').insert({ order_id: value.orderId, title: value.title, task_type: value.type || 'general', assigned_to: value.assignedTo || null, created_by: id });
      if (error) throw error;
    }
    ,async updateTask(id, value) {
      const { error } = await client.from('order_tasks').update({ status: value.status, assigned_to: value.assignedTo || null, completed_at: value.status === 'done' ? new Date().toISOString() : null, updated_at: new Date().toISOString() }).eq('id', id);
      if (error) throw error;
    }
    ,async submitPaymentProof(value) {
      const id = await this.id(); if (!id) throw new Error('Please sign in first.');
      const { error } = await client.from('order_payment_proofs').insert({ order_id: value.orderId, submitted_by: id, amount: Number(value.amount), reference: value.reference, payment_method: value.method || 'upi', note: value.note || null });
      if (error) throw error;
    }
    ,async reviewPaymentProof(id, decision, note = '') {
      const { error } = await client.rpc('review_svara_payment_proof', { p_proof_id: id, p_decision: decision, p_note: note || null });
      if (error) throw error;
    }
    ,async logCommunication(value) {
      const id = await this.id(); if (!id) throw new Error('Please sign in first.');
      const { error } = await client.from('order_communications').insert({ order_id: value.orderId, created_by: id, channel: 'whatsapp', template_key: value.template || null, recipient: value.recipient, message: value.message, status: 'sent', sent_at: new Date().toISOString() });
      if (error) throw error;
    }
    ,async customers() {
      const id = await this.id(); if (!id) return [];
      const { data, error } = await client.from('reseller_customers').select('*').eq('reseller_id', id).order('updated_at', { ascending: false });
      if (error) throw error;
      return (data || []).map(row => ({ ...row, id: row.id, name: row.full_name, phone: row.phone, l1: row.address_line || '', city: row.city || '', state: row.state || '', pin: row.pincode || '' }));
    }
    ,async saveCustomer(value) {
      const id = await this.id(); if (!id) throw new Error('Please sign in first.');
      const { error } = await client.from('reseller_customers').upsert({ reseller_id: id, full_name: value.name, phone: value.phone, address_line: value.l1 || null, city: value.city || null, state: value.state || null, pincode: value.pin || null, updated_at: new Date().toISOString() }, { onConflict: 'reseller_id,phone' });
      if (error) throw error;
    }
  };
  const assets = {
    async upload(file) {
      const allowed = ['image/jpeg', 'image/png', 'image/webp', 'video/mp4'];
      if (!file || !allowed.includes(file.type)) {
        const error = new Error('Use JPG, PNG, WebP, or MP4 files only.');
        error.code = 'invalid_argument';
        throw error;
      }
      if (file.size > 5 * 1024 * 1024) {
        const error = new Error('File is too large. Maximum size is 5 MB.');
        error.code = 'invalid_argument';
        throw error;
      }
      const path = `${Date.now()}-${Math.random().toString(36).slice(2)}-${file.name.replace(/[^a-zA-Z0-9._-]/g, '-')}`;
      const { error } = await client.storage.from('product-images').upload(path, file, { upsert: true, contentType: file.type });
      if (error) throw error;
      const { data } = client.storage.from('product-images').getPublicUrl(path);
      return { id: data.publicUrl, contentType: file.type };
    }
  };
  window.svaraSupabaseDb = { doc, collection: name => wrapCollection(name) };
  window.svaraSupabaseUser = authUser;
  window.svaraSupabaseAssets = assets;
})();
