"""Plot the two pin traces and both timing experiments. Requires matplotlib."""
from verify import ROOT, residuals, trace
import matplotlib
matplotlib.use('Agg')
from matplotlib import pyplot as plt

navy, teal, rust, grid = '#18365c', '#087f80', '#b84f22', '#dbe3eb'
plt.rcParams.update({'text.color':navy, 'axes.labelcolor':navy, 'xtick.color':navy,
                     'ytick.color':navy, 'font.size':10, 'axes.edgecolor':grid,
                     'axes.spines.top':False, 'axes.spines.right':False})
fig, axes = plt.subplots(2,2,figsize=(12,6.4), layout='constrained')
for ax, n in zip(axes[0], [24,25]):
    t0, channels, falls = trace(n)
    time = [(10*i-t0)/1000 for i in range(7000)]
    for k,(name,c,color) in enumerate(zip(('Fault','Permit','Stimulus'),channels,(navy,teal,rust))):
        ax.plot(time, [(2-k)*5 + x/25 + 1.5 for x in c],lw=1.5,color=color)
    ax.set(xlim=(-0.4,2.1),ylim=(-1,15),yticks=[1.5,6.5,11.5],
           yticklabels=['Stimulus','Permit','Fault'],xlabel='Time from fault rising edge (µs)')
    ax.axvline(0,linestyle=':',color=navy,lw=1)
    ax.set_title(f'Trial {n}   /   {falls[0]:,.1f} ns   /   '+('Pass' if n==24 else 'Trip'),loc='left',weight='bold',pad=10)
    if n==25:
        for k,delay in enumerate(falls[1:]):
            ax.text(1.14,6.3-5*k,f'{delay/1000:.3f} µs',color=[teal,rust][k],weight='bold')
_, a, b = residuals()
for ax, vals, label in zip(axes[1], [a,b], ['Fixed loopback','Delay sweep']):
    ax.set_title(f'{label}   /   {len(vals)} trials   /   MAE {sum(map(abs,vals))/len(vals):.2f} ns',loc='left',weight='bold',pad=10)
    ax.axhline(0,color=navy,lw=.85)
    ax.scatter(range(1,len(vals)+1),vals,s=19 if len(vals)==30 else 12,c=[rust if abs(y)>10 else teal for y in vals],zorder=3)
    ax.set(ylim=(-21.5,21.5),yticks=[-20,-10,0,10,20],xlabel='Validation trial in acquisition order',ylabel='Residual (ns)')
    ax.grid(axis='y',color=grid)
fig.get_layout_engine().set(w_pad=.18,h_pad=.12,hspace=.1)
fig.savefig(ROOT/'docs/results.png',dpi=145)
